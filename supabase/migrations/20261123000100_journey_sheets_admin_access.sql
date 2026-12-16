begin;

create or replace function public.journey_driver_name()
returns text language sql stable security definer set search_path = ''
as $$
  select coalesce(nullif(btrim(p.full_name), ''), nullif(auth.jwt()->>'email', ''), p.id::text)
  from public.profiles p
  where p.id = auth.uid()
    and p.is_active is distinct from false
    and p.role in ('admin', 'driver', 'master_driver', 'truck_driver', 'truck_master_driver')
$$;

commit;
