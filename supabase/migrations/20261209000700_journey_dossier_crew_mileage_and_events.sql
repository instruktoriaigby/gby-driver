begin;

create or replace function public.journey_driver_dossier_report(
  p_journey_id uuid, p_driver_id uuid, p_driver_name text, p_secondary boolean, p_year integer, p_mode text
)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  modes text[] := public.journey_report_modes();
  today date := (statement_timestamp() at time zone 'Europe/Vilnius')::date;
  report_year integer := coalesce(p_year, extract(year from today)::integer);
  year_start date;
  last_day date;
  recent_start date;
  requested_name_key text := lower(regexp_replace(regexp_replace(btrim(p_driver_name), '_[0-9]{4}$', ''),
    '[[:space:]]+', ' ', 'g'));
  response jsonb;
begin
  if cardinality(modes) = 0 or (p_mode is not null and not (p_mode = any (modes))) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if report_year not between 2000 and 2099 then raise exception 'journey_dossier_driver_unavailable'; end if;
  year_start := make_date(report_year, 1, 1);
  last_day := least(today, make_date(report_year, 12, 31));
  recent_start := (last_day + 1 - interval '3 months')::date;

  with crew as materialized (
    select j.id as journey_id, fleet.mode, c.driver_id, c.driver_name, c.is_primary,
      lower(regexp_replace(regexp_replace(btrim(c.driver_name), '_[0-9]{4}$', ''),
        '[[:space:]]+', ' ', 'g')) as name_key,
      public.journey_incident_driver_key(regexp_replace(btrim(c.driver_name), '_[0-9]{4}$', '')) as incident_name_key
    from public.journey_sheets j
    cross join lateral (select public.journey_approval_mode(j) as mode) fleet
    cross join lateral (
      select j.driver_id, j.driver_name, true as is_primary
      union all
      select d.driver_id, d.driver_name, false from public.journey_drivers d
      where d.journey_id = j.id and d.driver_id is distinct from j.driver_id
      union all
      select null::uuid, btrim(j.co_driver_name), false
      where nullif(btrim(j.co_driver_name), '') is not null
        and public.journey_incident_driver_key(regexp_replace(btrim(j.co_driver_name), '_[0-9]{4}$', ''))
          is distinct from public.journey_incident_driver_key(regexp_replace(btrim(j.driver_name), '_[0-9]{4}$', ''))
        and not exists (
          select from public.journey_drivers d where d.journey_id = j.id and d.driver_id is distinct from j.driver_id
        )
    ) c
    where fleet.mode = any (modes)
  ), linked_names as (
    select c.mode, c.name_key, min(c.driver_id::text)::uuid as account_id
    from crew c group by c.mode, c.name_key having count(distinct c.driver_id) = 1
  ), people as materialized (
    select c.*, coalesce(c.driver_id, n.account_id) as account_id,
      coalesce(c.driver_id::text, n.account_id::text, c.mode || ':' || c.name_key) as driver_key
    from crew c left join linked_names n using (mode, name_key)
  ), candidates as materialized (
    select p.driver_key, p.driver_name, j.started_at
    from people p join public.journey_sheets j on j.id = p.journey_id
    where (p_journey_id is not null and p.journey_id = p_journey_id and (
        (p_driver_id is not null and p.account_id = p_driver_id)
        or (p_driver_id is null and p.is_primary <> coalesce(p_secondary, false))
      ))
      or (p_journey_id is null and (p_mode is null or p.mode = p_mode) and (
        (p_driver_id is not null and p.account_id = p_driver_id)
        or (p_driver_id is null and p.name_key = requested_name_key)
      ))
    union all
    select d.driver_id::text, d.driver_name, null::timestamptz
    from public.journey_dossier_drivers() d
    where p_journey_id is null and p_driver_id = d.driver_id and (p_mode is null or d.mode = p_mode)
  ), person as materialized (
    select c.driver_key, c.driver_name
    from candidates c
    where (select count(distinct other.driver_key) from candidates other) = 1
    order by c.started_at desc nulls last, c.driver_name
    limit 1
  ), driver_assignments as materialized (
    select p.journey_id, array_agg(distinct p.incident_name_key) as incident_keys
    from people p join person s using (driver_key)
    group by p.journey_id
  ), crew_trips as (
    select distinct c.journey_id from crew c join driver_assignments a using (journey_id)
    where not c.is_primary
  ), driver_trips as materialized (
    select j.*, c.journey_id is not null as shared_trip,
      (j.started_at at time zone 'Europe/Vilnius')::date as first_day,
      coalesce((j.ended_at at time zone 'Europe/Vilnius')::date, today) as last_trip_day
    from driver_assignments a join public.journey_sheets j on j.id = a.journey_id
    left join crew_trips c on c.journey_id = a.journey_id
  ), incident_entries as materialized (
    select h.kind, h.occurred_on, h.quantity, h.indicator, h.comment, h.recorded_date
    from driver_assignments a join public.journey_incident_history h using (journey_id)
    where h.occurred_on between year_start and last_day
      and (h.driver_name_key is null or h.driver_name_key = any (a.incident_keys))
  ), annual as (
    select coalesce(sum(h.quantity) filter (where h.kind = 'fuel_theft'), 0) as fuel_theft_count,
      coalesce(sum(h.quantity) filter (where h.kind = 'traffic_accident'), 0) as traffic_accident_count,
      coalesce(sum(h.quantity) filter (where h.kind = 'cargo_damage'), 0) as cargo_defect_count
    from incident_entries h
  ), driving as (
    select j.last_trip_day, case when j.shared_trip then 2 else 1 end as mileage_divisor,
      case when j.end_odometer >= j.start_odometer
        then j.end_odometer::bigint - j.start_odometer end as distance,
      case when j.start_fuel is not null and j.end_fuel is not null
        then j.start_fuel + coalesce(j.fuel_purchased_override, purchased.liters, 0)
          - j.end_fuel + coalesce(j.fuel_stolen_liters, 0) end as consumed,
      j.report_board_l100 as board_rate
    from driver_trips j
    left join lateral (
      select sum(e.quantity_liters) as liters from public.journey_expenses e
      where e.journey_id = j.id and e.expense_type = 'fuel' and e.recorded_at <= j.ended_at
    ) purchased on j.fuel_purchased_override is null
    where j.ended_at is not null and j.last_trip_day between least(year_start, recent_start) and last_day
  ), fuel_rates as (
    select scope.period,
      round(100 * sum(d.consumed) filter (where d.consumed >= 0)
        / nullif(sum(d.distance) filter (where d.consumed >= 0), 0), 2) as actual_rate,
      round(sum(d.board_rate * d.distance)::numeric / nullif(sum(d.distance) filter (where d.board_rate is not null), 0), 2)
        as board_rate
    from (values ('annual', year_start), ('recent', recent_start)) scope(period, from_day)
    left join driving d on d.last_trip_day >= scope.from_day and d.distance > 0
    group by scope.period
  ), fine_entries as materialized (
    select (e.recorded_at at time zone 'Europe/Vilnius')::date as occurred_on,
      e.currency::text as currency, e.amount, e.description
    from driver_trips j join public.journey_expenses e on e.journey_id = j.id
    where e.expense_type = 'fine' and (e.recorded_at at time zone 'Europe/Vilnius')::date between year_start and last_day
  ), fine_totals as (
    select e.currency, count(*) as count, sum(e.amount) as amount
    from fine_entries e group by e.currency
  ), claim_totals as (
    select count(*) as count, coalesce(sum(c.amount_eur), 0) as amount
    from driver_trips j join public.journey_claims c on c.journey_id = j.id
    where c.claim_date between year_start and last_day
      and (c.accident_number is null or c.accident_number <= j.traffic_accident_count)
  ), work_days as (
    select count(distinct n) as total, count(distinct n) filter (where j.shared_trip) as crew_days
    from generate_series(0, last_day - year_start) n
    join driver_trips j on year_start + n between j.first_day and j.last_trip_day
  )
  select to_jsonb(annual) || jsonb_build_object(
    'driver_name', person.driver_name,
    'year', report_year,
    'as_of', last_day,
    'recent_from', recent_start,
    'first_journey', (select min(first_day) from driver_trips where first_day <= last_day),
    'work_days', (select total from work_days),
    'crew_days', (select crew_days from work_days),
    'distance_km', (select sum(distance::numeric / mileage_divisor) from driving where last_trip_day >= year_start),
    'mileage', (
      select jsonb_object_agg(period.unit, jsonb_build_object(
        'from', period.start_day, 'to', last_day, 'km', totals.km
      ))
      from (
        select unit, date_trunc(unit, last_day::timestamp)::date as start_day
        from (values ('week'), ('month')) units(unit)
      ) period
      cross join lateral (
        select case when count(*) = 0 then 0 else sum(d.distance::numeric / d.mileage_divisor) end as km
        from driving d where d.last_trip_day >= period.start_day
      ) totals
    ),
    'eco_score', (select j.report_eco_score from driver_trips j
      where j.ended_at is not null and j.last_trip_day <= last_day and j.report_eco_score is not null
      order by j.ended_at desc, j.id desc limit 1),
    'eco_average', (select round(avg(report_eco_score)::numeric, 2) from driver_trips
      where ended_at is not null and last_trip_day between recent_start and last_day),
    'actual_fuel_rate', (select actual_rate from fuel_rates where period = 'annual'),
    'board_fuel_rate', (select board_rate from fuel_rates where period = 'annual'),
    'recent_fuel_rate', (select actual_rate from fuel_rates where period = 'recent'),
    'fines', coalesce((select jsonb_agg(to_jsonb(f) order by f.currency) from fine_totals f), '[]'::jsonb),
    'fine_entries', coalesce((select jsonb_agg(to_jsonb(f) order by f.occurred_on desc, f.currency, f.amount, f.description)
      from fine_entries f), '[]'::jsonb),
    'incident_entries', coalesce((select jsonb_agg(to_jsonb(h) order by h.occurred_on desc, h.kind, h.indicator, h.comment)
      from incident_entries h where h.kind in ('traffic_accident', 'cargo_damage')), '[]'::jsonb),
    'claims', (select to_jsonb(c) from claim_totals c)
  ) into response from person cross join annual;

  if response is null then raise exception 'journey_dossier_driver_unavailable'; end if;
  return response;
end;
$$;

notify pgrst, 'reload schema';
commit;
