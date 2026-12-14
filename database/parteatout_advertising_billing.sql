
create table public.parteatout_billing_checkouts (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.parteatout_restaurants(id),
 special_id uuid not null references public.parteatout_specials(id),
 plan_id text not null references public.parteatout_plans(id) check(plan_id in ('single','monthly_five','monthly_unlimited')),
 livemode boolean not null,
 state text not null default 'pending' check(state in ('pending','completed','expired','failed')),
 stripe_session_id text unique,
 stripe_subscription_id text unique,
 stripe_customer_id text,
 subscription_state text,
 created_at timestamptz not null default now()
);
create unique index parteatout_one_pending_checkout on public.parteatout_billing_checkouts(restaurant_id,livemode) where state='pending';
create index parteatout_billing_checkouts_owner_idx on public.parteatout_billing_checkouts(restaurant_id,livemode);
create table public.parteatout_billing_payments (
 reference text primary key,
 checkout_id uuid not null references public.parteatout_billing_checkouts(id),
 livemode boolean not null,
 amount_cents integer not null check(amount_cents>0),
 payment_intents text[] not null default '{}',
 period_start timestamptz not null,
 period_end timestamptz not null check(period_end>period_start),
 entitlement_id uuid unique references public.parteatout_entitlements(id),
 risk_state text not null default 'clear' check(risk_state in ('clear','blocked'))
);
create index parteatout_billing_pi_idx on public.parteatout_billing_payments using gin(payment_intents);
create table public.parteatout_billing_events (
 event_id text primary key, livemode boolean not null, event_type text not null, processed_at timestamptz not null default now()
);
create table public.parteatout_billing_risk (
 payment_intent text not null, livemode boolean not null, primary key(payment_intent,livemode)
);
create table public.parteatout_publication_usage (
 entitlement_id uuid not null references public.parteatout_entitlements(id),
 special_id uuid not null references public.parteatout_specials(id),
 created_at timestamptz not null default now(), primary key(entitlement_id,special_id)
);
alter table public.parteatout_billing_checkouts enable row level security;
alter table public.parteatout_billing_payments enable row level security;
alter table public.parteatout_billing_events enable row level security;
alter table public.parteatout_billing_risk enable row level security;
alter table public.parteatout_publication_usage enable row level security;
revoke all on public.parteatout_billing_checkouts,public.parteatout_billing_payments,public.parteatout_billing_events,public.parteatout_billing_risk,public.parteatout_publication_usage from public,anon,authenticated;
grant select,insert,update,delete on public.parteatout_billing_checkouts,public.parteatout_billing_payments,public.parteatout_billing_events,public.parteatout_billing_risk,public.parteatout_publication_usage to service_role;
-- All paid publication is serialized on the restaurant row; usage is immutable.
create function public.parteatout_apply_paid_publication(p_ent uuid,p_special uuid) returns timestamptz language plpgsql security invoker set search_path='' as $$
declare e public.parteatout_entitlements%rowtype; exp timestamptz; lim integer; used integer; until_at timestamptz;
begin
 select * into strict e from public.parteatout_entitlements where id=p_ent;
 perform 1 from public.parteatout_restaurants where id=e.restaurant_id for update;
 select expires_at into exp from public.parteatout_specials where id=p_special and restaurant_id=e.restaurant_id;
 if exp is null or exp<=now() or e.starts_at>now() or e.ends_at<=now() then raise exception 'Special or plan expired'; end if;
 select max_specials into lim from public.parteatout_plans where id=e.plan_id;
 if not exists(select 1 from public.parteatout_publication_usage where entitlement_id=p_ent and special_id=p_special) then
   select count(*) into used from public.parteatout_publication_usage where entitlement_id=p_ent;
   if lim is not null and used>=lim then raise exception 'Posting limit reached'; end if;
   insert into public.parteatout_publication_usage(entitlement_id,special_id) values(p_ent,p_special);
 end if;
 until_at:=least(exp,e.ends_at);
 insert into public.parteatout_publications(special_id,entitlement_id,published_until) values(p_special,p_ent,until_at) on conflict(special_id) do update set entitlement_id=excluded.entitlement_id,published_until=excluded.published_until where public.parteatout_publications.published_until<excluded.published_until;
 return until_at;
end $$;
create function public.parteatout_publish_paid(p_user uuid,p_special uuid) returns timestamptz language plpgsql security invoker set search_path='' as $$
declare rid uuid; e record;
begin
 select s.restaurant_id into rid from public.parteatout_specials s join public.parteatout_restaurants r on r.id=s.restaurant_id where s.id=p_special and r.owner_id=p_user and s.expires_at>now() for update of r;
 if rid is null then raise exception 'Special not found or expired'; end if;
 if exists(select 1 from public.parteatout_publications where special_id=p_special and published_until>now()) then raise exception 'Special is already published'; end if;
 for e in select en.id from public.parteatout_entitlements en join public.parteatout_plans pl on pl.id=en.plan_id where en.restaurant_id=rid and en.plan_id<>'founding_free' and en.starts_at<=now() and en.ends_at>now() and (pl.max_specials is null or (select count(*) from public.parteatout_publication_usage u where u.entitlement_id=en.id)<pl.max_specials or exists(select 1 from public.parteatout_publication_usage u where u.entitlement_id=en.id and u.special_id=p_special)) order by en.ends_at loop
   return public.parteatout_apply_paid_publication(e.id,p_special);
 end loop;
 raise exception 'No paid advertising credits available';
end $$;
create function public.parteatout_reserve_checkout(p_user uuid,p_restaurant uuid,p_special uuid,p_plan text,p_live boolean) returns jsonb language plpgsql security invoker set search_path='' as $$
declare c public.parteatout_billing_checkouts%rowtype; 
begin
 perform 1 from public.parteatout_restaurants where id=p_restaurant and owner_id=p_user for update;
 if not found then raise exception 'Restaurant not owned by you'; end if;
 if not exists(select 1 from public.parteatout_specials where id=p_special and restaurant_id=p_restaurant and expires_at>now()) then raise exception 'Special not found or expired'; end if;
 if p_plan not in ('single','monthly_five','monthly_unlimited') then raise exception 'Invalid plan'; end if;
 select * into c from public.parteatout_billing_checkouts where restaurant_id=p_restaurant and livemode=p_live and state='pending';
 if found then
   if c.plan_id<>p_plan or c.special_id<>p_special then raise exception 'Finish or let your previous checkout expire first'; end if;
   return to_jsonb(c);
 end if;
 if p_live and exists(select 1 from public.parteatout_publications where special_id=p_special and published_until>now()) then raise exception 'Special already published'; end if;
 if exists(select 1 from public.parteatout_billing_checkouts where restaurant_id=p_restaurant and livemode=p_live and stripe_subscription_id is not null and coalesce(subscription_state,'incomplete') not in ('canceled','incomplete_expired')) then raise exception 'A monthly plan already exists; use existing credits or manage your subscription'; end if;
 insert into public.parteatout_billing_checkouts(restaurant_id,special_id,plan_id,livemode) values(p_restaurant,p_special,p_plan,p_live) returning * into c;
 return to_jsonb(c);
end $$;
create function public.parteatout_bind_checkout(p_checkout uuid,p_session text) returns void language plpgsql security invoker set search_path='' as $$
begin
 update public.parteatout_billing_checkouts set stripe_session_id=p_session where id=p_checkout and (stripe_session_id is null or stripe_session_id=p_session);
 if not found then raise exception 'Checkout session mismatch'; end if;
end $$;
create function public.parteatout_billing_event(p_event text,p_type text,p_live boolean,p_payload jsonb) returns text language plpgsql security invoker set search_path='' as $$
declare c public.parteatout_billing_checkouts%rowtype; pay public.parteatout_billing_payments%rowtype; ent uuid; ref text; pi text; pis text[]; st timestamptz; en timestamptz; risk boolean; substate text; action text:=p_payload->>'action'; 
begin
 insert into public.parteatout_billing_events(event_id,livemode,event_type) values(p_event,p_live,p_type) on conflict(event_id) do nothing;
 if not found then return 'duplicate'; end if;
 if action='risk' then
   pi:=p_payload->>'payment_intent'; if pi is null then raise exception 'Payment reference missing'; end if;
   perform pg_advisory_xact_lock(hashtextextended(pi,0));
   insert into public.parteatout_billing_risk(payment_intent,livemode) values(pi,p_live) on conflict do nothing;
   for pay in select * from public.parteatout_billing_payments where livemode=p_live and payment_intents@>array[pi] loop
     select * into c from public.parteatout_billing_checkouts where id=pay.checkout_id;
     perform 1 from public.parteatout_restaurants where id=c.restaurant_id for update;
     update public.parteatout_billing_payments set risk_state='blocked' where reference=pay.reference;
     if pay.entitlement_id is not null then
       update public.parteatout_entitlements set ends_at=greatest(starts_at+interval '1 millisecond',least(ends_at,now())) where id=pay.entitlement_id;
       update public.parteatout_publications set published_until=least(published_until,now()) where entitlement_id=pay.entitlement_id;
     end if;
   end loop;
   return 'risk_recorded';
 end if;
 select * into c from public.parteatout_billing_checkouts where livemode=p_live and (id=(p_payload->>'checkout_id')::uuid or stripe_subscription_id=p_payload->>'subscription_id' or stripe_session_id=p_payload->>'session_id');
 if not found then raise exception 'Checkout mapping missing'; end if;
 perform 1 from public.parteatout_restaurants where id=c.restaurant_id for update;
 select * into strict c from public.parteatout_billing_checkouts where id=c.id;
 if (p_payload->>'session_id' is not null and c.stripe_session_id is not null and c.stripe_session_id<>p_payload->>'session_id') or (p_payload->>'subscription_id' is not null and c.stripe_subscription_id is not null and c.stripe_subscription_id<>p_payload->>'subscription_id') then raise exception 'Stripe object mismatch'; end if;
 if p_payload->>'plan' is not null and c.plan_id<>p_payload->>'plan' then raise exception 'Plan mismatch'; end if;
 if action='session' then
    update public.parteatout_billing_checkouts set stripe_session_id=coalesce(stripe_session_id,p_payload->>'session_id'),stripe_subscription_id=coalesce(stripe_subscription_id,p_payload->>'subscription_id'),stripe_customer_id=coalesce(stripe_customer_id,p_payload->>'customer_id'),state=case when state='completed' then state when p_payload->>'state' in ('expired','failed','completed') then p_payload->>'state' else state end where id=c.id;
    return 'session_recorded';
 end if;
 if action='subscription' then
    if c.plan_id='single' then raise exception 'Invalid subscription'; end if;
    substate:=p_payload->>'subscription_state';
    update public.parteatout_billing_checkouts set stripe_subscription_id=coalesce(stripe_subscription_id,p_payload->>'subscription_id'),stripe_customer_id=coalesce(stripe_customer_id,p_payload->>'customer_id'),subscription_state=substate,state=case when substate='incomplete_expired' and state='pending' then 'expired' else state end where id=c.id;
    if substate in ('canceled','unpaid','incomplete_expired','paused') then
      update public.parteatout_entitlements e set ends_at=greatest(e.starts_at+interval '1 millisecond',least(e.ends_at,now())) from public.parteatout_billing_payments b where b.checkout_id=c.id and b.entitlement_id=e.id and e.ends_at>now();
      update public.parteatout_publications p set published_until=least(p.published_until,now()) from public.parteatout_billing_payments b where b.checkout_id=c.id and b.entitlement_id=p.entitlement_id;
    end if;
    return 'subscription_recorded';
 end if;
 if action<>'paid' then raise exception 'Unsupported action'; end if;
 if (p_payload->>'amount_cents')::integer<>(select price_cents from public.parteatout_plans where id=c.plan_id) then raise exception 'Paid amount mismatch'; end if;
 if (c.plan_id='single')<>(p_payload->>'subscription_id' is null) then raise exception 'Purchase type mismatch'; end if;
 ref:=p_payload->>'reference'; st:=(p_payload->>'period_start')::timestamptz; en:=(p_payload->>'period_end')::timestamptz;
 if c.plan_id='single' then en:=st+interval '7 days'; end if;
 if en<=st or en>st+interval '32 days' then raise exception 'Invalid period'; end if;
 select coalesce(array_agg(value order by value),'{}'::text[]) into pis from jsonb_array_elements_text(coalesce(p_payload->'payment_intents','[]'::jsonb));
 if cardinality(pis)=0 then raise exception 'Missing Stripe payment evidence'; end if;
 -- Risk handler takes the same advisory locks. Restaurant row is already locked;
 -- a concurrent risk handler rolls back on deadlock and Stripe retries.
 foreach pi in array pis loop perform pg_advisory_xact_lock(hashtextextended(pi,0)); end loop;
 risk:=coalesce((p_payload->>'risk')::boolean,false) or exists(select 1 from public.parteatout_billing_risk where livemode=p_live and payment_intent=any(pis));
 insert into public.parteatout_billing_payments(reference,checkout_id,livemode,amount_cents,payment_intents,period_start,period_end,risk_state) values(ref,c.id,p_live,(p_payload->>'amount_cents')::integer,pis,st,en,case when risk then 'blocked' else 'clear' end) on conflict(reference) do nothing;
 if not found then return 'payment_already_processed'; end if;
 substate:=p_payload->>'subscription_state';
 update public.parteatout_billing_checkouts set state='completed',stripe_session_id=coalesce(stripe_session_id,p_payload->>'session_id'),stripe_subscription_id=coalesce(stripe_subscription_id,p_payload->>'subscription_id'),stripe_customer_id=coalesce(stripe_customer_id,p_payload->>'customer_id'),subscription_state=coalesce(substate,subscription_state) where id=c.id;
 if not p_live then return 'test_payment_recorded'; end if;
 if risk or en<=now() or (c.plan_id<>'single' and (coalesce(substate,'incomplete') not in ('active','past_due') or c.subscription_state in ('canceled','unpaid','paused','incomplete_expired'))) then return 'payment_recorded_without_publication'; end if;
 insert into public.parteatout_entitlements(restaurant_id,plan_id,payment_reference,starts_at,ends_at) values(c.restaurant_id,c.plan_id,ref,st,en) returning id into ent;
 update public.parteatout_billing_payments set entitlement_id=ent where reference=ref;
 -- First paid period publishes chosen draft if still eligible; renewals reset credits.
 if st<=now() and exists(select 1 from public.parteatout_specials where id=c.special_id and expires_at>now()) and not exists(select 1 from public.parteatout_billing_payments where checkout_id=c.id and reference<>ref) then
    perform public.parteatout_apply_paid_publication(ent,c.special_id);
 end if;
 return 'fulfilled';
end $$;
revoke execute on function public.parteatout_apply_paid_publication(uuid,uuid),public.parteatout_publish_paid(uuid,uuid),public.parteatout_reserve_checkout(uuid,uuid,uuid,text,boolean),public.parteatout_bind_checkout(uuid,text),public.parteatout_billing_event(text,text,boolean,jsonb) from public,anon,authenticated;
grant execute on function public.parteatout_apply_paid_publication(uuid,uuid),public.parteatout_publish_paid(uuid,uuid),public.parteatout_reserve_checkout(uuid,uuid,uuid,text,boolean),public.parteatout_bind_checkout(uuid,text),public.parteatout_billing_event(text,text,boolean,jsonb) to service_role;
