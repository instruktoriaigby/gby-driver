begin;

create table public.journey_account_employment (
  user_id uuid primary key references auth.users(id) on delete cascade,
  hired_on date not null check (isfinite(hired_on))
);

alter table public.journey_account_employment enable row level security;
revoke all on public.journey_account_employment from public, anon, authenticated;

create function public.save_created_staff_account()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  details jsonb := new.raw_app_meta_data->'gby_staff_account';
  account_role public.profiles.role%type;
  fleet public.profiles.transport_mode%type;
  name text := nullif(btrim(details->>'full_name'), '');
  hire_date date;
begin
  if jsonb_typeof(details) is distinct from 'object' then return new; end if;
  if name is null or char_length(name) > 150
    or coalesce(details->>'role', '') not in ('driver', 'master_driver', 'instructor', 'truck_driver', 'truck_master_driver', 'truck_instructor')
    or coalesce(details->>'hired_on', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
    raise exception 'invalid_staff_account';
  end if;
  hire_date := (details->>'hired_on')::date;
  account_role := details->>'role';
  fleet := case when left(account_role::text, 6) = 'truck_' then 'truck' else 'car_transporter' end;
  insert into public.profiles(id, full_name, email, role, transport_mode)
  values (new.id, name, new.email, account_role, fleet)
  on conflict (id) do update set full_name = excluded.full_name, email = excluded.email,
    role = excluded.role, transport_mode = excluded.transport_mode;
  insert into public.journey_account_employment(user_id, hired_on) values (new.id, hire_date);
  return new;
end;
$$;

revoke all on function public.save_created_staff_account() from public, anon, authenticated;
create trigger zz_save_created_staff_account after insert on auth.users
for each row execute function public.save_created_staff_account();

create or replace function public.journey_driver_dossier_report(
  p_journey_id uuid, p_driver_id uuid, p_driver_name text, p_secondary boolean, p_year integer, p_mode text
)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  modes text[] := public.journey_report_modes();
  own_report boolean := cardinality(modes) = 0 and public.journey_driver_name() is not null;
  today date := (statement_timestamp() at time zone 'Europe/Vilnius')::date;
  report_year integer := coalesce(p_year, extract(year from today)::integer);
  year_start date;
  last_day date;
  recent_start date;
  requested_name_key text := lower(regexp_replace(regexp_replace(btrim(p_driver_name), '_[0-9]{4}$', ''),
    '[[:space:]]+', ' ', 'g'));
  response jsonb;
begin
  if own_report then
    if p_journey_id is not null or p_driver_id is distinct from auth.uid() then
      raise exception 'journey_forbidden' using errcode = '42501';
    end if;
    modes := array['car_transporter', 'truck'];
  end if;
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
    union all
    select auth.uid()::text, public.journey_driver_name(), null::timestamptz where own_report
  ), person as materialized (
    select c.driver_key, c.driver_name
    from candidates c
    where (select count(distinct other.driver_key) from candidates other) = 1
    order by c.started_at desc nulls last, c.driver_name
    limit 1
  ), driver_assignments as materialized (
    select p.journey_id, array_agg(distinct p.incident_name_key) as incident_keys
    from people p join person s using (driver_key)
    where not own_report or p.driver_id = auth.uid()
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
    select h.kind, h.occurred_on, h.quantity, h.indicator, h.comment, h.recorded_date, h.claim_status,
      case when not own_report then h.loading_place end as loading_place,
      case when not own_report then h.unloading_place end as unloading_place,
      case when not own_report then h.source_id end as source_id
    from driver_assignments a join public.journey_incident_history h using (journey_id)
    where h.occurred_on between year_start and last_day
      and (h.driver_name_key is null or h.driver_name_key = any (a.incident_keys))
  ), annual as (
    select coalesce(sum(h.quantity) filter (where h.kind = 'fuel_theft'), 0) as fuel_theft_count,
      coalesce(sum(h.quantity) filter (where h.kind = 'traffic_accident'), 0) as traffic_accident_count,
      coalesce(sum(h.quantity) filter (where h.kind = 'cargo_damage'), 0) as cargo_defect_count
    from incident_entries h
  ), driving as (
    select j.last_trip_day,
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
  ), mileage_trips as materialized (
    select j.id, j.started_at, coalesce(j.ended_at, statement_timestamp()) as trip_end,
      j.ended_at, j.start_odometer, j.end_odometer,
      (j.report_progress->>'measured_at')::timestamptz as measured_at,
      (j.report_progress->>'odometer')::integer as measured_odometer,
      case when j.shared_trip then 2 else 1 end as divisor
    from driver_trips j
    where j.started_at < (last_day + 1)::timestamp at time zone 'Europe/Vilnius'
      and j.last_trip_day >= year_start
      and j.start_odometer is not null
  ), mileage_readings as (
    select j.id, j.divisor, r.measured_at, max(r.odometer) as odometer
    from mileage_trips j
    cross join lateral (
      select j.started_at as measured_at, j.start_odometer as odometer
      union all select j.measured_at, j.measured_odometer
      where j.measured_at > j.started_at and j.measured_at <= j.trip_end
        and j.measured_odometer >= j.start_odometer
        and (j.end_odometer is null or j.measured_odometer <= j.end_odometer)
      union all select j.ended_at, j.end_odometer
      where j.ended_at >= j.started_at and j.end_odometer >= j.start_odometer
    ) r
    group by j.id, j.divisor, r.measured_at
  ), mileage_segments as (
    select id, divisor, lag(measured_at) over trip as from_time, measured_at as to_time,
      odometer::numeric - lag(odometer) over trip as km
    from mileage_readings
    window trip as (partition by id order by measured_at)
  ), last_mileage as (
    select max((to_time at time zone 'Europe/Vilnius')::date) as day
    from mileage_segments where km > 0
      and (to_time at time zone 'Europe/Vilnius')::date between year_start and last_day
  ), mileage_periods as (
    select unit, start_day, end_day, start_day::timestamp at time zone 'Europe/Vilnius' as starts_at,
      (end_day + 1)::timestamp at time zone 'Europe/Vilnius' as ends_at
    from last_mileage l
    cross join lateral (values
      ('week', date_trunc('week', last_day::timestamp)::date, last_day),
      ('month', date_trunc('month', last_day::timestamp)::date, last_day),
      ('year', year_start, last_day),
      ('last_week', date_trunc('week', l.day::timestamp)::date,
        least(last_day, date_trunc('week', l.day::timestamp)::date + 6)),
      ('last_month', date_trunc('month', l.day::timestamp)::date,
        least(last_day, (date_trunc('month', l.day::timestamp) + interval '1 month - 1 day')::date))
    ) periods(unit, start_day, end_day)
    where start_day is not null
    union all
    select 'average_' || p.unit, from_day, to_day,
      from_day::timestamp at time zone 'Europe/Vilnius',
      (to_day + 1)::timestamp at time zone 'Europe/Vilnius'
    from (values ('week', interval '1 week'), ('month', interval '1 month')) p(unit, step)
    cross join lateral generate_series(date_trunc(p.unit, year_start::timestamp),
      date_trunc(p.unit, last_day::timestamp), p.step) b(period_start)
    cross join lateral (
      select greatest(year_start, b.period_start::date) as from_day,
        least(last_day, (b.period_start + p.step)::date - 1) as to_day
    ) bounds
    where from_day <= to_day
  ), mileage_totals as (
    select p.unit, p.start_day, p.end_day, case when measured.km is not null then round(measured.km, 1)
        when coverage.incomplete then null else 0 end as km,
      coalesce(measured.estimated, false) as estimated, coverage.incomplete, measured.km as measured_km
    from mileage_periods p
    cross join lateral (
      select sum(s.km / s.divisor
          * extract(epoch from least(s.to_time, p.ends_at) - greatest(s.from_time, p.starts_at))
          / nullif(extract(epoch from s.to_time - s.from_time), 0)) as km,
        bool_or(s.km > 0 and (s.from_time < p.starts_at or s.to_time > p.ends_at)) as estimated
      from mileage_segments s
      where s.to_time > p.starts_at and s.from_time < p.ends_at and s.km >= 0
    ) measured
    cross join lateral (
      select p.unit not in ('average_week', 'average_month') and exists (
        select from driver_trips j
        where j.started_at < p.ends_at and coalesce(j.ended_at, statement_timestamp()) >= p.starts_at
          and not exists (
            select from mileage_segments s where s.id = j.id and s.km >= 0
              and s.to_time > p.starts_at and s.from_time < p.ends_at
          )
      ) as incomplete
    ) coverage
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
      and (not own_report or e.recorded_by = auth.uid())
  ), fine_totals as (
    select e.currency, count(*) as count, sum(e.amount) as amount
    from fine_entries e group by e.currency
  ), claim_entries as materialized (
    select c.claim_date as occurred_on, c.reason, c.amount_eur, c.claim_status
    from driver_trips j join public.journey_claims c on c.journey_id = j.id
    where not own_report and c.claim_date between year_start and last_day
      and (c.accident_number is null or c.accident_number <= j.traffic_accident_count)
  ), claim_totals as (
    select count(*) as count, coalesce(sum(c.amount_eur), 0) as amount from claim_entries c
  ), driver_defects as (
    select (d.created_at at time zone 'Europe/Vilnius')::date as occurred_on, d.stage,
      d.explanation as comment,
      case when not own_report then d.loading_place end as loading_place,
      case when not own_report then d.unloading_place end as unloading_place,
      case when not own_report then d.defect_location end as defect_location
    from public.defects d join person s on s.driver_key = d.driver_id::text
    where d.stage in ('transport', 'unloading', 'loading_own')
      and d.created_at >= (year_start::timestamp at time zone 'Europe/Vilnius')
      and d.created_at < ((last_day + 1)::timestamp at time zone 'Europe/Vilnius')
      and (own_report or d.transport_mode::text = any (modes))
  ), rating_months as (
    select date_trunc('month', j.ended_at at time zone 'Europe/Vilnius')::date as month,
      p.mode, s.driver_key,
      array_agg(distinct 'name:' || p.name_key) filter (where p.driver_id is null) as historical_keys
    from people p join person s using (driver_key)
    join public.journey_sheets j on j.id = p.journey_id
    where j.ended_at >= (year_start::timestamp at time zone 'Europe/Vilnius')
      and j.ended_at < ((last_day + 1)::timestamp at time zone 'Europe/Vilnius')
      and (not own_report or p.driver_id = auth.uid())
    group by 1, p.mode, s.driver_key
  ), rating_history as (
    select m.month, m.mode, public.journey_driver_rating_data(m.month, m.mode, 0,
      array[m.driver_key] || coalesce(m.historical_keys, '{}'::text[])) as rating
    from rating_months m
  ), work_days as (
    select count(distinct n) as total, count(distinct n) filter (where j.shared_trip) as crew_days
    from generate_series(0, last_day - year_start) n
    join driver_trips j on year_start + n between j.first_day and j.last_trip_day
  ), employment_date as (
    select coalesce(account.hired_on, legacy.hired_on) as hired_on
    from person p
    left join public.journey_account_employment account on account.user_id = case
      when p.driver_key ~ '^[0-9a-f-]{36}$' then p.driver_key::uuid end
    left join public.journey_driver_employment legacy on legacy.name_key = public.journey_employment_name_key(p.driver_name)
      and (
        select count(distinct c.driver_id) from crew c
        where public.journey_employment_name_key(c.driver_name) = legacy.name_key
      ) <= 1
  ), employment_window as (
    select e.hired_on, case when first_trip.day is not null then greatest(e.hired_on, first_trip.day) end as coverage_start
    from employment_date e
    cross join (select min(first_day) as day from driver_trips where first_day <= last_day) first_trip
    where e.hired_on <= last_day
  ), employment_stats as (
    select last_day - e.hired_on + 1 as company_days,
      case when e.coverage_start is not null then
        round(100 * (1 - trips.days::numeric / (last_day - e.coverage_start + 1)), 1)
      end as off_trip_percent
    from employment_window e
    cross join lateral (
      select coalesce(sum(upper(span) - lower(span)), 0) as days
      from unnest((
        select range_agg(daterange(greatest(e.coverage_start, j.first_day), least(last_day, j.last_trip_day) + 1))
        from driver_trips j
        where e.coverage_start is not null and j.first_day <= last_day and j.last_trip_day >= e.coverage_start
          and j.last_trip_day >= j.first_day
      )) as covered(span)
    ) trips
  )
  select to_jsonb(annual) || jsonb_build_object(
    'driver_name', person.driver_name,
    'year', report_year,
    'as_of', last_day,
    'recent_from', recent_start,
    'first_journey', (select min(first_day) from driver_trips where first_day <= last_day),
    'hired_on', (select hired_on from employment_date),
    'company_days', (select company_days from employment_stats),
    'off_trip_percent', (select off_trip_percent from employment_stats),
    'work_days', (select total from work_days),
    'crew_days', (select crew_days from work_days),
    'distance_km', (select km from mileage_totals where unit = 'year'),
    'mileage', (
      select jsonb_object_agg(unit, jsonb_build_object(
        'from', start_day, 'to', end_day, 'km', km, 'estimated', estimated, 'incomplete', incomplete
      ))
      from mileage_totals where unit in ('week', 'month', 'last_week', 'last_month')
    ),
    'average_mileage', jsonb_build_object(
      'week', (select round(avg(measured_km), 1) from mileage_totals where unit = 'average_week'),
      'month', (select round(avg(measured_km), 1) from mileage_totals where unit = 'average_month')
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
    'claims', (select to_jsonb(c) from claim_totals c),
    'claim_entries', coalesce((select jsonb_agg(to_jsonb(c) order by c.occurred_on desc, c.claim_status, c.reason)
      from claim_entries c), '[]'::jsonb),
    'driver_defects', coalesce((select jsonb_agg(to_jsonb(d) order by d.occurred_on desc, d.stage, d.comment)
      from driver_defects d), '[]'::jsonb),
    'rating_history', coalesce((select jsonb_agg(jsonb_build_object('month', r.month, 'mode', r.mode) || r.rating
      order by r.month desc, r.mode) from rating_history r), '[]'::jsonb),
    'staff_view', not own_report
  ) into response from person cross join annual;

  if response is null then raise exception 'journey_dossier_driver_unavailable'; end if;
  return response;
end;
$$;

notify pgrst, 'reload schema';
commit;
