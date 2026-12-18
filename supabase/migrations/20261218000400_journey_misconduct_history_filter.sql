begin;

create function public.journey_history_matches_misconduct(p_journey_id uuid, p_filter text)
returns boolean language sql stable security definer set search_path = ''
as $$
  with journey as materialized (
    select j.id, date_trunc('year', coalesce(j.ended_at, statement_timestamp()) at time zone 'Europe/Vilnius')::date as first_day
    from public.journey_sheets j
    where j.id = p_journey_id and public.journey_report_editable(j)
      and p_filter in ('misconduct', 'fraud')
  ), subjects as materialized (
    select j.first_day, coalesce(c.driver_id, account.driver_id) as driver_id,
      case when c.driver_id is null then c.mode || ':' || c.name_key end as historical_key
    from journey j
    join public.journey_incident_crew c on c.journey_id = j.id
    left join lateral (
      select min(d.driver_id::text)::uuid as driver_id
      from public.journey_dossier_drivers() d
      where c.driver_id is null and d.mode = c.mode
        and lower(regexp_replace(regexp_replace(btrim(d.driver_name), '_[0-9]{4}$', ''),
          '[[:space:]]+', ' ', 'g')) = c.name_key
      having count(distinct d.driver_id) = 1
    ) account on c.driver_id is null
  )
  select exists (
    select from subjects s join public.journey_driver_misconduct e
      on e.driver_id = s.driver_id or e.historical_driver_key = s.historical_key
    where e.removed_at is null and e.occurred_on >= s.first_day
      and e.occurred_on < (s.first_day + interval '1 year')::date
      and (p_filter = 'misconduct' or e.fraud)
  ) or (p_filter = 'fraud' and exists (
    select from subjects s join public.journey_driver_conduct flag using (driver_id) where flag.active
  ))
$$;

revoke all on function public.journey_history_matches_misconduct(uuid, text) from public, anon, authenticated;
grant execute on function public.journey_history_matches_misconduct(uuid, text) to authenticated;

do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_history_page(jsonb,jsonb,integer,timestamptz,uuid,uuid[],boolean)'::regprocedure
  );
  anchor constant text := 'and (not p_closed_only or j.ended_at is not null)';
begin
  if strpos(definition, anchor) = 0 then raise exception 'journey_history_misconduct_filter_source_not_found'; end if;
  execute replace(definition, anchor, anchor || $sql$
    and (coalesce(p_filters->>'misconduct', 'all') = 'all'
      or public.journey_history_matches_misconduct(j.id, p_filters->>'misconduct'))$sql$);
end;
$$;

notify pgrst, 'reload schema';
commit;
