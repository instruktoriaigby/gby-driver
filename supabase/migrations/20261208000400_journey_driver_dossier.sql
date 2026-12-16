begin;

create function public.journey_driver_dossier(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  subject public.journey_sheets;
  today date := (statement_timestamp() at time zone 'Europe/Vilnius')::date;
  year_start date;
  last_day date;
  recent_start date;
  driver_key text;
  identified_driver uuid;
  matching_drivers integer;
  response jsonb;
begin
  select j.* into subject from public.journey_sheets j
  where j.id = p_id and public.journey_report_editable(j);
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  year_start := date_trunc('year', coalesce((subject.ended_at at time zone 'Europe/Vilnius')::date, today))::date;
  last_day := least(today, (year_start + interval '1 year - 1 day')::date);
  recent_start := (last_day + 1 - interval '3 months')::date;
  driver_key := lower(regexp_replace(btrim(subject.driver_name), '[[:space:]]+', ' ', 'g'));
  select count(distinct j.driver_id), min(j.driver_id::text)::uuid
    into matching_drivers, identified_driver
  from public.journey_sheets j
  where j.driver_id is not null and public.journey_report_editable(j)
    and public.journey_approval_mode(j) is not distinct from public.journey_approval_mode(subject)
    and lower(regexp_replace(btrim(j.driver_name), '[[:space:]]+', ' ', 'g')) = driver_key;
  identified_driver := coalesce(subject.driver_id, case when matching_drivers = 1 then identified_driver end);

  with driver_trips as materialized (
    select j.*,
      (j.started_at at time zone 'Europe/Vilnius')::date as first_day,
      coalesce((j.ended_at at time zone 'Europe/Vilnius')::date, today) as last_trip_day
    from public.journey_sheets j
    where public.journey_report_editable(j) and (
      j.driver_id = identified_driver
      or (j.driver_id is null and (subject.driver_id is null or matching_drivers <= 1)
        and public.journey_approval_mode(j) is not distinct from public.journey_approval_mode(subject)
        and lower(regexp_replace(btrim(j.driver_name), '[[:space:]]+', ' ', 'g')) = driver_key)
    )
  ), annual as (
    select coalesce(sum(fuel_theft_count), 0) as fuel_theft_count,
      coalesce(sum(traffic_accident_count), 0) as traffic_accident_count,
      coalesce(sum(cargo_defect_count), 0) as cargo_defect_count
    from driver_trips where last_trip_day between year_start and last_day and first_day <= last_day
  ), driving as (
    select j.last_trip_day, case when j.end_odometer >= j.start_odometer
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
  ), fine_totals as (
    select e.currency::text as currency, count(*) as count, sum(e.amount) as amount
    from driver_trips j join public.journey_expenses e on e.journey_id = j.id
    where e.expense_type = 'fine' and (e.recorded_at at time zone 'Europe/Vilnius')::date between year_start and last_day
    group by e.currency
  ), claim_totals as (
    select count(*) as count, coalesce(sum(c.amount_eur), 0) as amount
    from driver_trips j join public.journey_claims c on c.journey_id = j.id
    where c.claim_date between year_start and last_day
      and (c.accident_number is null or c.accident_number <= j.traffic_accident_count)
  ), work_days as (
    select count(*) as total from generate_series(0, last_day - year_start) n
    where exists (
      select from driver_trips j where year_start + n between j.first_day and j.last_trip_day
    )
  )
  select to_jsonb(annual) || jsonb_build_object(
    'driver_name', subject.driver_name,
    'year', extract(year from year_start)::integer,
    'as_of', last_day,
    'recent_from', recent_start,
    'first_journey', (select min(first_day) from driver_trips where first_day <= last_day),
    'work_days', (select total from work_days),
    'distance_km', (select sum(distance) from driving where last_trip_day >= year_start),
    'trip_in_year', coalesce((subject.ended_at at time zone 'Europe/Vilnius')::date, today) between year_start and last_day
      and (subject.started_at at time zone 'Europe/Vilnius')::date <= last_day,
    'eco_score', (select j.report_eco_score from driver_trips j
      where j.ended_at is not null and j.last_trip_day <= last_day and j.report_eco_score is not null
      order by j.ended_at desc, j.id desc limit 1),
    'eco_average', (select round(avg(report_eco_score)::numeric, 2) from driver_trips
      where ended_at is not null and last_trip_day between recent_start and last_day),
    'actual_fuel_rate', (select actual_rate from fuel_rates where period = 'annual'),
    'board_fuel_rate', (select board_rate from fuel_rates where period = 'annual'),
    'recent_fuel_rate', (select actual_rate from fuel_rates where period = 'recent'),
    'fines', coalesce((select jsonb_agg(to_jsonb(f) order by f.currency) from fine_totals f), '[]'::jsonb),
    'claims', (select to_jsonb(c) from claim_totals c)
  ) into response from annual;
  return response;
end;
$$;

revoke all on function public.journey_driver_dossier(uuid) from public, anon, authenticated;
grant execute on function public.journey_driver_dossier(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
