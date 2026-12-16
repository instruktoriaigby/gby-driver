begin;

create function public.journey_driver_active_task_counts()
returns jsonb language sql stable security definer set search_path = ''
as $$
  with access as (
    select public.journey_report_modes() as modes
  ), counts as materialized (
    select t.driver_id, count(*) as active_task_count
    from public.tasks t cross join access a
    where t.driver_id is not null and t.transport_mode::text = any (a.modes)
      and t.status is distinct from 'done'
    group by t.driver_id
  ), crew as materialized (
    select distinct c.mode, c.name_key, c.driver_id
    from public.journey_incident_crew c cross join access a
    where c.mode = any (a.modes) and nullif(c.name_key, '') is not null
      and exists (select from counts)
  ), linked as (
    select mode, name_key, min(driver_id::text)::uuid as driver_id
    from crew group by mode, name_key
    having count(distinct driver_id) = 1
  ), names as (
    select c.name_key, min(coalesce(c.driver_id, l.driver_id)::text)::uuid as driver_id
    from crew c left join linked l using (mode, name_key)
    group by c.name_key
    having count(distinct coalesce(c.driver_id::text, l.driver_id::text, c.mode || ':' || c.name_key)) = 1
  ), aliases as (
    select driver_id, array_agg(name_key order by name_key) as name_keys
    from names group by driver_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'driver_id', c.driver_id, 'active_task_count', c.active_task_count,
    'name_keys', coalesce(a.name_keys, '{}'::text[])
  ) order by c.driver_id), '[]'::jsonb)
  from counts c left join aliases a using (driver_id)
$$;

revoke all on function public.journey_driver_active_task_counts() from public, anon, authenticated;
grant execute on function public.journey_driver_active_task_counts() to authenticated;

notify pgrst, 'reload schema';
commit;
