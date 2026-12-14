create or replace function public.parteatout_publish_paid(p_user uuid,p_special uuid) returns timestamptz language plpgsql security invoker set search_path='' as $$
declare rid uuid; e record;
begin
 select s.restaurant_id into rid from public.parteatout_specials s join public.parteatout_restaurants r on r.id=s.restaurant_id where s.id=p_special and r.owner_id=p_user and s.expires_at>now() for update of r;
 if rid is null then raise exception 'Special not found or expired'; end if;
 if exists(select 1 from public.parteatout_publications where special_id=p_special and published_until>now()) then raise exception 'Special is already published'; end if;
 for e in select en.id from public.parteatout_entitlements en join public.parteatout_plans pl on pl.id=en.plan_id where en.restaurant_id=rid and en.plan_id<>'founding_free' and not exists(select 1 from public.parteatout_billing_payments b where b.entitlement_id=en.id and b.risk_state='blocked') and en.starts_at<=now() and en.ends_at>now() and (pl.max_specials is null or (select count(*) from public.parteatout_publication_usage u where u.entitlement_id=en.id)<pl.max_specials or exists(select 1 from public.parteatout_publication_usage u where u.entitlement_id=en.id and u.special_id=p_special)) order by en.ends_at loop
   return public.parteatout_apply_paid_publication(e.id,p_special);
 end loop;
 raise exception 'No paid advertising credits available';
end $$;
create or replace function public.parteatout_billing_event(p_event text,p_type text,p_live boolean,p_payload jsonb) returns text language plpgsql security invoker set search_path='' as $$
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
    if c.subscription_state in ('canceled','incomplete_expired') then substate:=c.subscription_state; end if;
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
 if exists(select 1 from public.parteatout_billing_payments where checkout_id=c.id and reference<>ref and period_start<en and period_end>st) then raise exception 'Overlapping Stripe billing period requires reconciliation'; end if;
 insert into public.parteatout_billing_payments(reference,checkout_id,livemode,amount_cents,payment_intents,period_start,period_end,risk_state) values(ref,c.id,p_live,(p_payload->>'amount_cents')::integer,pis,st,en,case when risk then 'blocked' else 'clear' end) on conflict(reference) do nothing;
 if not found then return 'payment_already_processed'; end if;
 substate:=p_payload->>'subscription_state';
 update public.parteatout_billing_checkouts set state='completed',stripe_session_id=coalesce(stripe_session_id,p_payload->>'session_id'),stripe_subscription_id=coalesce(stripe_subscription_id,p_payload->>'subscription_id'),stripe_customer_id=coalesce(stripe_customer_id,p_payload->>'customer_id'),subscription_state=case when subscription_state in ('canceled','incomplete_expired') then subscription_state else coalesce(substate,subscription_state) end where id=c.id;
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
