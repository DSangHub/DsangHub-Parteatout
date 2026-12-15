-- Use the object path, not the same-named column on the joined restaurant.
alter policy parteatout_menu_upload on storage.objects with check (
 bucket_id = 'parteatout-menus' and exists (
  select 1 from public.parteatout_restaurants r
  where r.id::text = (storage.foldername(storage.objects.name))[1]
    and r.owner_id = (select auth.uid())
 )
);
alter policy parteatout_menu_delete on storage.objects using (
 bucket_id = 'parteatout-menus' and exists (
  select 1 from public.parteatout_restaurants r
  where r.id::text = (storage.foldername(storage.objects.name))[1]
    and r.owner_id = (select auth.uid())
 )
);
-- Deleting a previous menu via Storage requires visibility of that object.
-- Restrict metadata/list visibility to the restaurant owner; public menu URLs remain public.
create policy parteatout_menu_owner_select on storage.objects
 for select to authenticated using (
 bucket_id = 'parteatout-menus' and exists (
  select 1 from public.parteatout_restaurants r
  where r.id::text = (storage.foldername(storage.objects.name))[1]
    and r.owner_id = (select auth.uid())
 )
);
