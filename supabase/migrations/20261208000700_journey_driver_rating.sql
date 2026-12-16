begin;

create table public.journey_rating_order_imports (
  id uuid primary key default gen_random_uuid(),
  imported_by uuid not null,
  created_at timestamptz not null default now(),
  completed_at timestamptz
);

create table public.journey_rating_orders (
  import_id uuid not null references public.journey_rating_order_imports(id) on delete cascade,
  truck_number text not null check (truck_number ~ '^[A-Z0-9]{2,20}$'),
  loaded_on date not null,
  delivered_on date not null,
  quantity integer not null check (quantity > 0),
  primary key (import_id, truck_number, delivered_on, loaded_on),
  check (loaded_on between date '2000-01-01' and delivered_on and delivered_on < date '2100-01-01')
);

create table public.journey_rating_order_days (
  delivered_on date primary key,
  import_id uuid not null references public.journey_rating_order_imports(id)
);

create table public.journey_rating_blocks (
  journey_id uuid primary key references public.journey_sheets(id) on delete cascade,
  quantity integer not null check (quantity between 0 and 9999),
  updated_at timestamptz not null default now(),
  updated_by uuid not null
);

alter table public.journey_rating_order_imports enable row level security;
alter table public.journey_rating_orders enable row level security;
alter table public.journey_rating_order_days enable row level security;
alter table public.journey_rating_blocks enable row level security;
revoke all on public.journey_rating_order_imports, public.journey_rating_orders,
  public.journey_rating_order_days, public.journey_rating_blocks from public, anon, authenticated;

create function public.journey_rating_import_orders(p_import_id uuid, p_rows jsonb, p_finish boolean)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  first_delivery date;
  last_delivery date;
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
    select min(delivered_on), max(delivered_on) into first_delivery, last_delivery
    from public.journey_rating_orders where import_id = p_import_id;
    if first_delivery is null then raise exception 'journey_rating_import_empty'; end if;

    insert into public.journey_rating_order_days (delivered_on, import_id)
    select first_delivery + n, p_import_id from generate_series(0, last_delivery - first_delivery) n
    order by n
    on conflict (delivered_on) do update set import_id = excluded.import_id;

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
  on conflict (import_id, truck_number, delivered_on, loaded_on)
  do update set quantity = excluded.quantity;

  return p_import_id;
end;
$$;

create function public.journey_rating_set_blocks(p_journey_id uuid, p_quantity integer)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  if not exists (
    select from public.journey_sheets j
    where j.id = p_journey_id and j.ended_at is not null and public.journey_report_editable(j)
  ) then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  if p_quantity is null or p_quantity not between 0 and 9999 then
    raise exception 'journey_rating_invalid_blocks';
  end if;
  insert into public.journey_rating_blocks (journey_id, quantity, updated_by)
  values (p_journey_id, p_quantity, auth.uid())
  on conflict (journey_id) do update
  set quantity = excluded.quantity, updated_by = excluded.updated_by, updated_at = clock_timestamp();
end;
$$;

create index journey_rating_closed_at on public.journey_sheets (ended_at) where ended_at is not null;

create function public.journey_driver_rating(p_month date, p_mode text, p_page integer)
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
    select j.id, j.driver_id, j.driver_name, j.truck_number,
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
    select range_agg(daterange(delivered_on, delivered_on + 1)) as dates
      from public.journey_rating_order_days
      where delivered_on between (select min(first_day) from trips) and month_end - 1
  ), trip_scores as materialized (
    select t.*, t.last_day - t.first_day as days,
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
        on d.delivered_on = o.delivered_on and d.import_id = o.import_id
      where o.truck_number = t.truck_number and o.loaded_on >= t.first_day
        and o.delivered_on between t.first_day and t.last_day
    ) o on true
  ), drivers as (
    select driver_key, (array_agg(driver_name order by last_day desc, id desc))[1] as driver_name,
      count(*) as trip_count, sum(days) as days, sum(distance) as distance,
      sum(eco * days) / nullif(sum(days) filter (where eco is not null), 0) as eco,
      sum(orders) as orders,
      sum(accidents + defects + fuel_thefts + cargo_thefts + blocks) as incidents,
      bool_and(eco is not null) as has_eco, bool_and(has_orders) as has_orders,
      bool_and(has_identity) as has_identity,
      bool_and(distance >= 0 and days > 0) is true and count(distance) = count(*) as valid_trips
    from trip_scores group by driver_key
  ), components as (
    select d.*,
      case when valid_trips then least(100, distance * 7 * 0.028 / nullif(days, 0)) end as distance_score,
      case when valid_trips and has_orders then least(100, orders * 7 * 41.0 / nullif(days, 0)) end as order_score
    from drivers d
  ), scores as (
    select c.*, case when has_eco and has_identity then
      round(distance_score * 0.25 + eco * 0.50 + order_score * 0.25 - incidents * 5, 2)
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
    'winners', coalesce((select jsonb_agg(jsonb_build_object('driver_name', driver_name, 'score', score)
      order by driver_name, driver_key) from ranked where place = 1), '[]'::jsonb),
    'rows', coalesce((select jsonb_agg(to_jsonb(d) - 'driver_key' order by place nulls last, driver_name, driver_key)
      from display d), '[]'::jsonb)
  ) into result;
  return result;
end;
$$;

create index journey_rating_orders_by_truck
  on public.journey_rating_orders (truck_number, delivered_on, loaded_on, import_id);

revoke all on function public.journey_rating_import_orders(uuid, jsonb, boolean),
  public.journey_driver_rating(date, text, integer), public.journey_rating_set_blocks(uuid, integer)
  from public, anon, authenticated;
grant execute on function public.journey_rating_import_orders(uuid, jsonb, boolean),
  public.journey_driver_rating(date, text, integer), public.journey_rating_set_blocks(uuid, integer) to authenticated;

notify pgrst, 'reload schema';
commit;
