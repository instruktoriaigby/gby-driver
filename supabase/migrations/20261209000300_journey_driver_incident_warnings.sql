begin;

create function public.journey_annual_driver_warnings(p_years integer[])
returns jsonb language sql stable security definer set search_path = ''
as $$
  with access as (
    select public.journey_report_modes() as report_modes,
      public.journey_expense_approval_modes() as review_modes,
      public.journey_driver_name() is not null as can_drive
  ), crew as materialized (
    select c.*
    from public.journey_incident_crew c cross join access a
    where c.mode = any (a.report_modes || a.review_modes) or a.can_drive
  ), linked_names as (
    select c.mode, c.name_key, min(c.driver_id::text)::uuid as driver_id
    from crew c group by c.mode, c.name_key having count(distinct c.driver_id) = 1
  ), identified as materialized (
    select c.*, coalesce(c.driver_id, n.driver_id) as account_id,
      coalesce(c.driver_id::text, n.driver_id::text, c.mode || ':' || c.name_key) as driver_key
    from crew c left join linked_names n using (mode, name_key)
  ), visible as materialized (
    select i.* from identified i cross join access a
    where i.mode = any (a.report_modes || a.review_modes)
      or (a.can_drive and i.account_id = auth.uid())
  ), assignments as (
    select v.journey_id, v.driver_key, v.account_id, min(v.driver_name) as driver_name,
      array_agg(distinct v.incident_name_key) as incident_keys
    from visible v group by v.journey_id, v.driver_key, v.account_id
  ), unique_names as (
    select i.name_key, min(i.driver_key) as driver_key
    from identified i group by i.name_key having count(distinct i.driver_key) = 1
  ), aliases as (
    select u.driver_key, array_agg(u.name_key) as name_keys from unique_names u group by u.driver_key
  ), counts as (
    select extract(year from h.occurred_on)::integer as year, a.driver_key, a.account_id as driver_id,
      (array_agg(a.driver_name order by h.occurred_on desc, a.driver_name))[1] as driver_name,
      coalesce(sum(h.quantity) filter (where h.kind = 'traffic_accident'), 0) as traffic_accident_count,
      coalesce(sum(h.quantity) filter (where h.kind = 'cargo_damage'), 0) as cargo_defect_count
    from assignments a join public.journey_incident_history h using (journey_id)
    where h.kind in ('traffic_accident', 'cargo_damage')
      and extract(year from h.occurred_on)::integer = any (p_years)
      and (h.driver_name_key is null or h.driver_name_key = any (a.incident_keys))
      and h.occurred_on <= (statement_timestamp() at time zone 'Europe/Vilnius')::date
    group by 1, a.driver_key, a.account_id
  )
  select coalesce(jsonb_agg(
    (to_jsonb(c) - 'driver_key') || jsonb_build_object('name_keys', coalesce(a.name_keys, '{}'::text[]))
    order by c.year desc, c.driver_name, c.driver_key
  ), '[]'::jsonb)
  from counts c left join aliases a using (driver_key)
  where c.traffic_accident_count >= 3 or c.cargo_defect_count >= 5
$$;

revoke all on function public.journey_annual_driver_warnings(integer[]) from public, anon, authenticated;
grant execute on function public.journey_annual_driver_warnings(integer[]) to authenticated;

notify pgrst, 'reload schema';
commit;
