begin;

-- Keep previously imported delivery dates and allow load-only uploads.
alter table public.journey_rating_orders
  drop constraint journey_rating_orders_pkey,
  alter column delivered_on drop not null,
  add constraint journey_rating_orders_load_date
    check (loaded_on >= date '2000-01-01' and loaded_on < date '2100-01-01');

create unique index journey_rating_orders_import_key on public.journey_rating_orders
  (import_id, truck_number, loaded_on, (coalesce(delivered_on, '-infinity'::date)));

create index journey_rating_orders_by_loading on public.journey_rating_orders
  (truck_number, loaded_on, import_id) include (quantity);

create index journey_rating_truck_handover on public.journey_sheets
  (truck_number, started_at desc, id desc) include (ended_at);

alter table public.journey_rating_order_days rename column delivered_on to loaded_on;

-- Rebuild the coverage map from completed imports without re-uploading their rows.
delete from public.journey_rating_order_days;

with imports as (
  select i.id, i.completed_at, min(o.loaded_on) as first_day, max(o.loaded_on) as last_day
  from public.journey_rating_order_imports i
  join public.journey_rating_orders o on o.import_id = i.id
  where i.completed_at is not null
  group by i.id
), covered_days as (
  select i.first_day + n as loaded_on, i.id, i.completed_at
  from imports i cross join lateral generate_series(0, i.last_day - i.first_day) n
)
insert into public.journey_rating_order_days (loaded_on, import_id)
select distinct on (loaded_on) loaded_on, id
from covered_days
order by loaded_on, completed_at desc, id desc;

create or replace function public.journey_rating_import_orders(p_import_id uuid, p_rows jsonb, p_finish boolean)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  first_loading date;
  last_loading date;
  import_completed_at timestamptz;
begin
  if cardinality(public.journey_report_modes()) <> 2 then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;

  if p_import_id is null and p_rows is null and p_finish is false then
    delete from public.journey_rating_order_imports
      where imported_by = auth.uid() and completed_at is null and created_at < now() - interval '1 day';
    insert into public.journey_rating_order_imports (imported_by) values (auth.uid())
      returning id into p_import_id;
    return p_import_id;
  end if;

  select completed_at into import_completed_at from public.journey_rating_order_imports
    where id = p_import_id and imported_by = auth.uid() for update;
  if not found then raise exception 'journey_rating_import_missing'; end if;
  if import_completed_at is not null then
    if p_finish is true and p_rows is null then return p_import_id; end if;
    raise exception 'journey_rating_import_missing';
  end if;

  if p_finish is true and p_rows is null then
    select min(loaded_on), max(loaded_on) into first_loading, last_loading
    from public.journey_rating_orders where import_id = p_import_id;
    if first_loading is null then raise exception 'journey_rating_import_empty'; end if;

    insert into public.journey_rating_order_days (loaded_on, import_id)
    select first_loading + n, p_import_id from generate_series(0, last_loading - first_loading) n
    order by n
    on conflict (loaded_on) do update set import_id = excluded.import_id;

    update public.journey_rating_order_imports set completed_at = clock_timestamp() where id = p_import_id;
    return p_import_id;
  end if;

  if p_finish is distinct from false or jsonb_typeof(p_rows) is distinct from 'array' then
    raise exception 'journey_rating_import_invalid';
  end if;
  if jsonb_array_length(p_rows) not between 1 and 2000 then
    raise exception 'journey_rating_import_invalid';
  end if;

  insert into public.journey_rating_orders (import_id, truck_number, loaded_on, delivered_on, quantity)
  select p_import_id, x.truck_number, x.loaded_on, x.delivered_on, x.quantity
  from jsonb_to_recordset(p_rows) x(truck_number text, loaded_on date, delivered_on date, quantity integer)
  on conflict (import_id, truck_number, loaded_on, (coalesce(delivered_on, '-infinity'::date)))
  do update set quantity = excluded.quantity;

  return p_import_id;
end;
$$;

create or replace function public.journey_driver_rating(p_month date, p_mode text, p_page integer)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  month_end date;
  month_closed boolean;
  result jsonb;
begin
  if p_mode is null or not (p_mode = any (public.journey_report_modes())) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if p_month is null or extract(day from p_month) <> 1
    or p_month not between date '2000-01-01' and date '2099-12-01'
    or p_page is null or p_page not between 0 and 10000 then
    raise exception 'journey_rating_invalid_period';
  end if;

  month_end := (p_month + interval '1 month')::date;
  month_closed := month_end <= (statement_timestamp() at time zone 'Europe/Vilnius')::date;
  with trips as materialized (
    select j.id, j.driver_id, j.driver_name, j.truck_number, j.started_at,
      lower(regexp_replace(regexp_replace(btrim(j.driver_name), '_[0-9]{4}$', ''),
        '[[:space:]]+', ' ', 'g')) as driver_name_key,
      (j.started_at at time zone 'Europe/Vilnius')::date as first_day,
      (j.ended_at at time zone 'Europe/Vilnius')::date as last_day,
      j.end_odometer - j.start_odometer as distance,
      case when j.report_eco_score between 0 and 100 then j.report_eco_score end as eco,
      coalesce(j.traffic_accident_count, 0) as accidents,
      coalesce(j.cargo_defect_count, 0) as defects,
      coalesce(j.fuel_theft_count, 0) as fuel_thefts
    from public.journey_sheets j
    where j.ended_at >= (p_month::timestamp at time zone 'Europe/Vilnius')
      and j.ended_at < (month_end::timestamp at time zone 'Europe/Vilnius')
      and public.journey_approval_mode(j) = p_mode
  ), identities as (
    select driver_name_key, count(distinct driver_id) as profile_count, min(driver_id::text) as profile_key
      from trips group by driver_name_key
  ), coverage as (
    select range_agg(daterange(loaded_on, loaded_on + 1)) as dates
      from public.journey_rating_order_days
      where loaded_on between (select min(first_day) from trips) and month_end - 1
  ), trip_scores as materialized (
    select t.*, case when t.last_day >= t.first_day then greatest(1, t.last_day - t.first_day) end as days,
      coalesce(t.driver_id::text, case when i.profile_count = 1 then i.profile_key
        when i.profile_count = 0 then 'name:' || t.driver_name_key else 'trip:' || t.id::text end) as driver_key,
      t.driver_id is not null or i.profile_count <= 1 as has_identity,
      coalesce(o.quantity, 0) as orders,
      case when t.last_day >= t.first_day
        then coalesce(daterange(t.first_day, t.last_day + 1) <@ c.dates, false)
        else false end as has_orders,
      coalesce(b.quantity, 0) as blocks,
      (select count(*) from public.journey_imported_incidents i
        where i.journey_id = t.id and i.incident_type = 'cargo_theft') as cargo_thefts
    from trips t join identities i using (driver_name_key) cross join coverage c
    left join public.journey_rating_blocks b on b.journey_id = t.id
    left join lateral (
      select sum(o.quantity) as quantity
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
  ), drivers as (
    select driver_key, (array_agg(driver_name order by last_day desc, id desc))[1] as driver_name,
      count(*) as trip_count, sum(days) as days, sum(distance) as distance,
      sum(eco * days) / nullif(sum(days) filter (where eco is not null), 0) as eco,
      sum(orders) as orders,
      sum(accidents + defects + fuel_thefts + cargo_thefts + blocks) as incidents,
      bool_and(eco is not null) as has_eco, bool_and(has_orders) as has_orders,
      bool_and(has_identity) as has_identity,
      bool_and(distance is not null and distance >= 0 and days is not null) as valid_trips
    from trip_scores group by driver_key
  ), raw_metrics as materialized (
    select d.driver_key, metric.name, metric.value
    from drivers d
    cross join lateral (values
      ('distance', d.distance::numeric / nullif(d.days, 0)),
      ('eco', case when d.has_eco then d.eco end),
      ('orders', case when d.has_orders then d.orders::numeric / nullif(d.days, 0) end),
      ('incidents', d.incidents * 100.0 / nullif(d.days, 0))
    ) metric(name, value)
    where d.valid_trips and d.has_identity
  ), benchmarks as (
    select name, percentile_cont(array[0.2, 0.8]::double precision[])
      within group (order by value::double precision) as cutoffs
    from raw_metrics group by name
  ), metric_scores as (
    select m.driver_key, m.name, m.value,
      (case
        when m.value is null then null
        when m.value::double precision = b.cutoffs[1] and b.cutoffs[1] = b.cutoffs[2] then 50
        when m.value::double precision <= b.cutoffs[1] then 0
        when m.value::double precision >= b.cutoffs[2] then 100
        else 100 * (m.value::double precision - b.cutoffs[1]) / (b.cutoffs[2] - b.cutoffs[1])
      end)::numeric as points
    from raw_metrics m join benchmarks b using (name)
  ), driver_metrics as (
    select driver_key,
      max(value) filter (where name = 'distance') as distance_per_day,
      max(value) filter (where name = 'orders') as orders_per_day,
      max(value) filter (where name = 'incidents') as incidents_per_100_days,
      max(points) filter (where name = 'distance') as distance_score,
      max(points) filter (where name = 'eco') as eco_score,
      max(points) filter (where name = 'orders') as order_score,
      100 - max(points) filter (where name = 'incidents') as incident_score
    from metric_scores group by driver_key
  ), components as (
    select d.*, m.distance_per_day, m.orders_per_day, m.incidents_per_100_days,
      m.distance_score, m.eco_score, m.order_score, m.incident_score
    from drivers d left join driver_metrics m using (driver_key)
  ), scores as (
    select c.*, case when order_score is not null and eco_score is not null then
      round(greatest(0, distance_score * 0.25 + eco_score * 0.50 + order_score * 0.25 - incidents * 5), 2)
    end as score from components c
  ), ranked as materialized (
    select s.*, case when score is not null then rank() over (order by score desc nulls last) end as place
    from scores s
  ), page as (
    select * from ranked order by place nulls last, driver_name, driver_key
    limit 25 offset (p_page * 25)
  ), display as (
    select p.*, (select jsonb_agg(jsonb_build_object(
      'id', t.id, 'truck_number', t.truck_number, 'first_day', t.first_day, 'last_day', t.last_day,
      'blocks', t.blocks
    ) order by t.last_day desc, t.id) from trip_scores t where t.driver_key = p.driver_key) as trips
    from page p
  )
  select jsonb_build_object(
    'month_closed', month_closed,
    'total', (select count(*) from ranked),
    'incomplete', (select count(*) from ranked where score is null),
    'benchmarks', coalesce((select jsonb_object_agg(name, array[
      round(cutoffs[1]::numeric, 6), round(cutoffs[2]::numeric, 6)
    ]) from benchmarks), '{}'::jsonb),
    'winners', coalesce((select jsonb_agg(jsonb_build_object('driver_name', driver_name, 'score', score)
      order by driver_name, driver_key) from ranked where place = 1), '[]'::jsonb),
    'rows', coalesce((select jsonb_agg(to_jsonb(d) - 'driver_key' order by place nulls last, driver_name, driver_key)
      from display d), '[]'::jsonb)
  ) into result;
  return result;
end;
$$;

notify pgrst, 'reload schema';
commit;
