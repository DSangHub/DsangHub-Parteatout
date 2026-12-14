
create table public.parteatout_pickup_menus (
 restaurant_id uuid primary key references public.parteatout_restaurants(id) on delete cascade,
 enabled boolean not null default false
);
create table public.parteatout_pickup_items (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.parteatout_restaurants(id) on delete cascade,
 name text not null check (length(trim(name)) between 1 and 120),
 description text not null default '' check(length(description)<=500),
 price_cents integer not null check(price_cents between 1 and 100000),
 available boolean not null default true
);
create index parteatout_pickup_items_restaurant_idx on public.parteatout_pickup_items(restaurant_id);
create table public.parteatout_pickup_orders (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.parteatout_restaurants(id),
 customer_id uuid not null references auth.users(id),
 customer_name text not null check(length(trim(customer_name)) between 1 and 100),
 phone text not null check(length(trim(phone)) between 7 and 40),
 items jsonb not null,
 subtotal_cents integer not null check(subtotal_cents between 1 and 1000000),
 status text not null default 'pending' check(status in ('pending','accepted','ready','completed','declined','cancelled')),
 created_at timestamptz not null default now()
);
create index parteatout_pickup_orders_restaurant_idx on public.parteatout_pickup_orders(restaurant_id,created_at desc);
create index parteatout_pickup_orders_customer_idx on public.parteatout_pickup_orders(customer_id,created_at desc);
alter table public.parteatout_pickup_menus enable row level security;
alter table public.parteatout_pickup_items enable row level security;
alter table public.parteatout_pickup_orders enable row level security;
revoke all on public.parteatout_pickup_menus, public.parteatout_pickup_items, public.parteatout_pickup_orders from public, anon, authenticated;
grant select on public.parteatout_pickup_menus, public.parteatout_pickup_items to anon, authenticated;
grant insert(restaurant_id,enabled),update(enabled) on public.parteatout_pickup_menus to authenticated;
grant insert(restaurant_id,name,description,price_cents,available),update(name,description,price_cents,available),delete on public.parteatout_pickup_items to authenticated;
grant select on public.parteatout_pickup_orders to authenticated;
grant insert(id,restaurant_id,customer_id,customer_name,phone,items),update(status) on public.parteatout_pickup_orders to authenticated;
create policy pickup_menu_public on public.parteatout_pickup_menus for select to anon,authenticated using(enabled);
create policy pickup_menu_owner on public.parteatout_pickup_menus for all to authenticated using(exists(select 1 from public.parteatout_restaurants r where r.id=restaurant_id and r.owner_id=(select auth.uid()))) with check(exists(select 1 from public.parteatout_restaurants r where r.id=restaurant_id and r.owner_id=(select auth.uid())));
create policy pickup_item_public on public.parteatout_pickup_items for select to anon,authenticated using(available and exists(select 1 from public.parteatout_pickup_menus m where m.restaurant_id=parteatout_pickup_items.restaurant_id and m.enabled));
create policy pickup_item_owner on public.parteatout_pickup_items for all to authenticated using(exists(select 1 from public.parteatout_restaurants r where r.id=restaurant_id and r.owner_id=(select auth.uid()))) with check(exists(select 1 from public.parteatout_restaurants r where r.id=restaurant_id and r.owner_id=(select auth.uid())));
create policy pickup_order_read on public.parteatout_pickup_orders for select to authenticated using(customer_id=(select auth.uid()) or exists(select 1 from public.parteatout_restaurants r where r.id=restaurant_id and r.owner_id=(select auth.uid())));
create policy pickup_order_request on public.parteatout_pickup_orders for insert to authenticated with check(customer_id=(select auth.uid()) and status='pending' and exists(select 1 from public.parteatout_pickup_menus m where m.restaurant_id=parteatout_pickup_orders.restaurant_id and m.enabled));
create policy pickup_order_owner_update on public.parteatout_pickup_orders for update to authenticated using(exists(select 1 from public.parteatout_restaurants r where r.id=restaurant_id and r.owner_id=(select auth.uid()))) with check(exists(select 1 from public.parteatout_restaurants r where r.id=restaurant_id and r.owner_id=(select auth.uid())));
create function public.parteatout_validate_pickup_order() returns trigger language plpgsql security invoker set search_path='' as $$
declare entry jsonb; item record; qty integer; seen uuid[]:=array[]::uuid[]; snapshot jsonb:='[]'::jsonb; total integer:=0;
begin
 if tg_op='UPDATE' then
   if new.status=old.status then return new; end if;
   if not ((old.status='pending' and new.status in ('accepted','declined')) or (old.status='accepted' and new.status in ('ready','cancelled')) or (old.status='ready' and new.status in ('completed','cancelled'))) then raise exception 'Invalid order status transition'; end if;
   return new;
 end if;
 if auth.uid() is null or new.customer_id<>auth.uid() then raise exception 'Sign in required'; end if;
 if not exists(select 1 from public.parteatout_pickup_menus m where m.restaurant_id=new.restaurant_id and m.enabled) then raise exception 'Pickup ordering is currently closed'; end if;
 if jsonb_typeof(new.items) is distinct from 'array' then raise exception 'Invalid cart'; end if;
 if jsonb_array_length(new.items) not between 1 and 20 then raise exception 'Cart must contain 1 to 20 items'; end if;
 for entry in select value from jsonb_array_elements(new.items) loop
   if jsonb_typeof(entry) is distinct from 'object' or coalesce(entry->>'quantity','') !~ '^[1-9][0-9]?$' then raise exception 'Invalid quantity'; end if;
   qty:=(entry->>'quantity')::integer;
   if qty>20 then raise exception 'Maximum quantity is 20'; end if;
   select i.id,i.name,i.price_cents into item from public.parteatout_pickup_items i where i.id=(entry->>'id')::uuid and i.restaurant_id=new.restaurant_id and i.available;
   if not found then raise exception 'An item is no longer available'; end if;
   if item.id=any(seen) then raise exception 'Duplicate item'; end if;
   if (entry->>'price_cents')::integer is distinct from item.price_cents then raise exception 'Menu price changed; refresh and try again'; end if;
   seen:=array_append(seen,item.id);
   total:=total+qty*item.price_cents;
   snapshot:=snapshot||jsonb_build_array(jsonb_build_object('id',item.id,'name',item.name,'quantity',qty,'price_cents',item.price_cents));
 end loop;
 new.items:=snapshot; new.subtotal_cents:=total; new.status:='pending'; new.created_at:=now(); return new;
end $$;
revoke execute on function public.parteatout_validate_pickup_order() from public,anon,authenticated;
create trigger parteatout_validate_pickup_order before insert or update on public.parteatout_pickup_orders for each row execute function public.parteatout_validate_pickup_order();
