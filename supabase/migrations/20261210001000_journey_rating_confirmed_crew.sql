begin;

create table public.journey_rating_confirmed_crews (
  journey_id uuid primary key references public.journey_sheets(id) on delete cascade
);
alter table public.journey_rating_confirmed_crews enable row level security;
revoke all on public.journey_rating_confirmed_crews from public, anon, authenticated;

create function public.journey_rating_set_confirmed_crew(p_journey_id uuid, p_confirmed boolean)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  if p_confirmed is null or not exists (
    select from public.journey_sheets j where j.id = p_journey_id and j.ended_at is not null
      and public.journey_report_editable(j)
  ) then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if p_confirmed then
    insert into public.journey_rating_confirmed_crews values (p_journey_id) on conflict do nothing;
  else
    delete from public.journey_rating_confirmed_crews where journey_id = p_journey_id;
  end if;
end;
$$;
revoke all on function public.journey_rating_set_confirmed_crew(uuid, boolean) from public, anon, authenticated;
grant execute on function public.journey_rating_set_confirmed_crew(uuid, boolean) to authenticated;

create or replace function public.journey_driver_rating_data(p_month date, p_mode text, p_page integer, p_subject_keys text[])
returns jsonb language plpgsql stable set search_path = ''
as $$
declare
  month_end date;
  month_closed boolean;
  result jsonb;
begin
  if p_month is null or extract(day from p_month) <> 1
    or p_month not between date '2000-01-01' and date '2099-12-01'
    or p_page is null or p_page not between 0 and 10000 then
    raise exception 'journey_rating_invalid_period';
  end if;

  month_end := (p_month + interval '1 month')::date;
  month_closed := month_end <= (statement_timestamp() at time zone 'Europe/Vilnius')::date;
  with trips as materialized (
    select j.id, j.driver_id, j.driver_name, j.co_driver_name, j.truck_number, j.started_at,
      (j.started_at at time zone 'Europe/Vilnius')::date as first_day,
      (j.ended_at at time zone 'Europe/Vilnius')::date as last_day,
      j.end_odometer - j.start_odometer as distance,
      case when j.report_eco_score between 0 and 100 then j.report_eco_score end as eco,
      coalesce(j.traffic_accident_count, 0) as accidents,
      coalesce(j.cargo_defect_count, 0) as defects,
      coalesce(j.fuel_theft_count, 0) as fuel_thefts,
      exists (select from public.journey_rating_confirmed_crews r where r.journey_id = j.id) as crew_confirmed
    from public.journey_sheets j
    where j.ended_at >= (p_month::timestamp at time zone 'Europe/Vilnius')
      and j.ended_at < (month_end::timestamp at time zone 'Europe/Vilnius')
      and public.journey_approval_mode(j) = p_mode
  ), trip_metrics as materialized (
    select t.*, case when t.last_day >= t.first_day then greatest(1, t.last_day - t.first_day) end as days,
      coalesce(o.quantity, 0) as orders,
      c.covered_days,
      greatest(0, t.last_day - t.first_day + 1) as calendar_days,
      coalesce(b.quantity, 0) as blocks,
      (select count(*) from public.journey_imported_incidents i
        where i.journey_id = t.id and i.incident_type = 'cargo_theft') as cargo_thefts
    from trips t
    cross join lateral (
      select count(*) as covered_days
      from public.journey_rating_order_days d
      where d.loaded_on between t.first_day and t.last_day
    ) c
    left join public.journey_rating_blocks b on b.journey_id = t.id
    left join lateral (
      select count(distinct o.order_number)
        + coalesce(sum(o.quantity) filter (where o.order_number is null), 0) as quantity
      from public.journey_rating_orders o
      join public.journey_rating_order_days d
        on d.loaded_on = o.loaded_on and d.import_id = o.import_id
      where o.truck_number = t.truck_number and o.loaded_on between t.first_day and t.last_day
        -- A handover day belongs to the most recently started trip that covers it.
        and not exists (
          select 1 from public.journey_sheets other
          where other.truck_number = t.truck_number
            and (other.started_at, other.id) > (t.started_at, t.id)
            and other.started_at < ((o.loaded_on + 1)::timestamp at time zone 'Europe/Vilnius')
            and (other.ended_at is null or (
              other.ended_at >= (o.loaded_on::timestamp at time zone 'Europe/Vilnius')
              and other.ended_at >= other.started_at
            ))
        )
    ) o on true
  ), crew as materialized (
    select t.id, participant.driver_id, participant.driver_name,
      lower(regexp_replace(regexp_replace(btrim(participant.driver_name), '_[0-9]{4}$', ''),
        '[[:space:]]+', ' ', 'g')) as driver_name_key,
      count(*) over (partition by t.id) as crew_size
    from trip_metrics t
    cross join lateral (
      with assigned as (
        select d.driver_id, d.driver_name from public.journey_drivers d
        where d.journey_id = t.id and d.driver_id is distinct from t.driver_id
      )
      select t.driver_id, t.driver_name
      union all
      select a.driver_id, a.driver_name from assigned a
      union all
      select null::uuid, btrim(t.co_driver_name)
      where nullif(btrim(t.co_driver_name), '') is not null
        and public.journey_incident_driver_key(regexp_replace(btrim(t.co_driver_name), '_[0-9]{4}$', ''))
          is distinct from public.journey_incident_driver_key(regexp_replace(btrim(t.driver_name), '_[0-9]{4}$', ''))
        and not exists (select from assigned)
    ) participant
  ), identities as (
    select driver_name_key, count(distinct driver_id) as profile_count, min(driver_id::text) as profile_key
    from crew group by driver_name_key
  ), trip_scores as materialized (
    select t.id, c.driver_name, t.truck_number, t.first_day, t.last_day, t.days,
      t.distance::numeric / case when c.crew_size > 1 or t.crew_confirmed then 1.7 else 1 end as distance,
      c.crew_size > 1 as crew_recorded, t.crew_confirmed,
      t.eco, t.orders, t.covered_days, t.calendar_days, t.blocks,
      t.accidents, t.defects, t.fuel_thefts, t.cargo_thefts,
      coalesce(c.driver_id::text, case when i.profile_count = 1 then i.profile_key
        when i.profile_count = 0 then 'name:' || c.driver_name_key
        else 'trip:' || t.id::text || ':' || c.driver_name_key end) as driver_key,
      c.driver_id is not null or i.profile_count <= 1 as has_identity
    from crew c join identities i using (driver_name_key)
    join trip_metrics t on t.id = c.id
  ), raw_metrics as materialized (
    select t.id, t.driver_key, metric.name, metric.value
    from trip_scores t
    cross join lateral (values
      ('distance', t.distance / nullif(t.days, 0)),
      ('orders', t.orders::numeric / nullif(least(t.days, t.covered_days), 0)),
      ('incidents', (t.accidents + t.defects + t.fuel_thefts + t.cargo_thefts + t.blocks) * 100.0 / nullif(t.days, 0))
    ) metric(name, value)
    where t.distance >= 0 and t.days is not null and t.has_identity
      and metric.value is not null
  ), benchmarks as (
    select name, percentile_cont(array[0.1, 0.9]::double precision[])
      within group (order by value::double precision) as cutoffs
    from raw_metrics group by name
  ), metric_scores as (
    select m.id, m.driver_key, m.name,
      (case
        when m.value::double precision = b.cutoffs[1] and b.cutoffs[1] = b.cutoffs[2] then 50
        when m.value::double precision <= b.cutoffs[1] then 0
        when m.value::double precision >= b.cutoffs[2] then 100
        else 100 * (m.value::double precision - b.cutoffs[1]) / (b.cutoffs[2] - b.cutoffs[1])
      end)::numeric as points
    from raw_metrics m join benchmarks b using (name)
  ), trip_components as (
    select id, driver_key,
      max(points) filter (where name = 'distance') as distance_score,
      max(points) filter (where name = 'orders') as order_score,
      100 - max(points) filter (where name = 'incidents') as incident_score
    from metric_scores group by id, driver_key
  ), scored_trips as materialized (
    select t.*, c.distance_score, c.order_score, c.incident_score,
      t.accidents + t.defects + t.fuel_thefts + t.cargo_thefts + t.blocks as incidents,
      case when c.distance_score is not null and c.order_score is not null and t.eco is not null then
        round(greatest(0, c.distance_score * 0.25 + t.eco * 0.50 + c.order_score * 0.25
          - (t.accidents + t.defects + t.fuel_thefts + t.cargo_thefts + t.blocks) * 5), 2)
      end as score
    from trip_scores t left join trip_components c using (id, driver_key)
  ), scores as (
    select driver_key, (array_agg(driver_name order by last_day desc, id desc))[1] as driver_name,
      count(*) as trip_count, sum(days) as days, sum(distance) as distance,
      sum(distance) / nullif(sum(days), 0) as distance_per_day,
      avg(eco) as eco, sum(orders) as orders,
      sum(orders)::numeric / nullif(sum(least(days, covered_days)), 0) as orders_per_day,
      avg(distance_score) as distance_score, avg(order_score) as order_score,
      sum(defects) as cargo_damage_count, sum(accidents) as traffic_accident_count,
      sum(incidents) as incidents, sum(incidents) * 100.0 / nullif(sum(days), 0) as incidents_per_100_days,
      avg(incident_score) as incident_score,
      sum(covered_days) as covered_days, sum(calendar_days) as calendar_days,
      sum(least(days, covered_days)) as order_days,
      bool_and(eco is not null) as has_eco, bool_and(covered_days > 0) as has_orders,
      sum(covered_days) < sum(calendar_days) as orders_partial,
      bool_and(has_identity) as has_identity,
      bool_and(distance is not null and distance >= 0 and days is not null) as valid_trips,
      case when count(score) = count(*) then round(avg(score), 2) end as score
    from scored_trips group by driver_key
  ), ranked as materialized (
    select s.*, case when score is not null then rank() over (order by score desc nulls last) end as place
    from scores s
  ), page as (
    select * from ranked order by place nulls last, driver_name, driver_key
    limit 25 offset (p_page * 25)
  ), display as (
    select p.*, (select jsonb_agg(jsonb_build_object(
      'id', t.id, 'truck_number', t.truck_number, 'first_day', t.first_day, 'last_day', t.last_day,
      'blocks', t.blocks, 'orders', t.orders, 'covered_days', t.covered_days, 'calendar_days', t.calendar_days,
      'score', t.score, 'crew_recorded', t.crew_recorded, 'crew_confirmed', t.crew_confirmed
    ) order by t.last_day desc, t.id) from scored_trips t where t.driver_key = p.driver_key) as trips
    from page p
  )
  select case when p_subject_keys is not null then coalesce((
    select jsonb_build_object('score', r.score, 'place', r.place, 'partial', r.orders_partial, 'month_closed', month_closed)
    from ranked r where r.driver_key = any (p_subject_keys)
    order by array_position(p_subject_keys, r.driver_key) limit 1
  ), jsonb_build_object('month_closed', month_closed)) else jsonb_build_object(
    'month_closed', month_closed,
    'total', (select count(*) from ranked),
    'incomplete', (select count(*) from ranked where score is null),
    'partial', (select count(*) from ranked where score is not null and orders_partial),
    'benchmarks', coalesce((select jsonb_object_agg(name, array[
      round(cutoffs[1]::numeric, 6), round(cutoffs[2]::numeric, 6)
    ]) from benchmarks), '{}'::jsonb),
    'winners', coalesce((select jsonb_agg(jsonb_build_object('driver_name', driver_name, 'score', score)
      order by driver_name, driver_key) from ranked where place = 1), '[]'::jsonb),
    'rows', coalesce((select jsonb_agg(to_jsonb(d) - 'driver_key' order by place nulls last, driver_name, driver_key)
      from display d), '[]'::jsonb)
  ) end into result;
  return result;
end;
$$;

notify pgrst, 'reload schema';
commit;
