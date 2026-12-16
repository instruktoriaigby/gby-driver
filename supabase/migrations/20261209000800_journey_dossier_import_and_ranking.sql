begin;

alter table public.journey_imported_incidents
  add column if not exists claim_status text check (claim_status in ('I', 'G', 'G/A')),
  add column if not exists loading_place text check (char_length(loading_place) <= 250),
  add column if not exists unloading_place text check (char_length(unloading_place) <= 250);

update public.journey_imported_incidents
set claim_status = upper(regexp_replace(indicator, '[[:space:]]', '', 'g'))
where incident_type = 'cargo_damage' and claim_status is null
  and upper(regexp_replace(indicator, '[[:space:]]', '', 'g')) in ('I', 'G', 'G/A');


create or replace view public.journey_incident_history as
select j.id as journey_id, counts.kind, events.occurred_on, events.quantity,
  events.indicator, events.comment, events.recorded_date,
  case when events.reported_driver_key = public.journey_incident_driver_key(regexp_replace(btrim(j.driver_name), '_[0-9]{4}$', ''))
      or (
        events.reported_driver_key = public.journey_incident_driver_key(regexp_replace(btrim(j.co_driver_name), '_[0-9]{4}$', ''))
        and not exists (
          select from public.journey_drivers d where d.journey_id = j.id and d.driver_id is distinct from j.driver_id
        )
      )
      or exists (
        select from public.journey_drivers d where d.journey_id = j.id
          and events.reported_driver_key = public.journey_incident_driver_key(regexp_replace(btrim(d.driver_name), '_[0-9]{4}$', ''))
      ) then events.reported_driver_key end as driver_name_key,
  events.claim_status, events.loading_place, events.unloading_place, events.source_id
from public.journey_sheets j
cross join lateral (values
  ('fuel_theft', j.fuel_theft_count),
  ('traffic_accident', j.traffic_accident_count),
  ('cargo_damage', j.cargo_defect_count)
) counts(kind, quantity)
cross join lateral (
  with imported as materialized (
    select i.occurred_on, i.indicator, i.comment, i.reported_driver, i.claim_status, i.loading_place, i.unloading_place, i.source_id
    from public.journey_imported_incidents i
    where i.journey_id = j.id and i.incident_type = counts.kind
    order by i.occurred_on desc, i.source, i.source_id
    limit greatest(0, counts.quantity)
  ), remaining as (
    select counts.quantity - (select count(*) from imported) as quantity,
      (coalesce(j.ended_at, j.started_at) at time zone 'Europe/Vilnius')::date as trip_date
  ), manual as materialized (
    select d.details, r.trip_date
    from remaining r
    cross join lateral jsonb_array_elements(coalesce(j.incident_details->counts.kind, '[]'::jsonb))
      with ordinality d(details, position)
    where d.position <= r.quantity
  )
  select i.occurred_on, 1::bigint as quantity, i.indicator, i.comment, true as recorded_date,
    public.journey_incident_driver_key(regexp_replace(btrim(i.reported_driver), '_[0-9]{4}$', '')) as reported_driver_key,
    i.claim_status, i.loading_place, i.unloading_place, i.source_id
  from imported i
  union all
  select coalesce((m.details->>'date')::date, m.trip_date),
    1::bigint, m.details->>'indicator', m.details->>'comment', m.details->>'date' is not null, null, null, null, null, null
  from manual m
  union all
  select r.trip_date, undocumented.quantity, null, null, false, null, null, null, null, null
  from remaining r cross join lateral (select r.quantity - (select count(*) from manual) as quantity) undocumented
  where undocumented.quantity > 0
) events
where counts.quantity > 0;

revoke all on public.journey_incident_history from public, anon, authenticated;

create or replace function public.journey_import_incidents(p_kind text, p_rows jsonb, p_apply boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_source text;
  v_count integer;
  response jsonb;
begin
  if cardinality(public.journey_report_modes()) = 0 then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  v_source := case p_kind when 'traffic_accident' then 'traffic_accidents_xls'
    when 'cargo_damage' then 'legal_defects' end;
  if v_source is null or p_apply is null or jsonb_typeof(p_rows) is distinct from 'array' then
    raise exception 'journey_invalid_import';
  end if;
  v_count := jsonb_array_length(p_rows);
  if v_count not between 1 and 5000 or exists (
    select from jsonb_to_recordset(p_rows) as r(row_no integer, external_id text, event_date date, plate text)
    where r.row_no is null or r.row_no < 2 or r.external_id is null
      or char_length(btrim(r.external_id)) not between 1 and 150
      or r.event_date is null or not isfinite(r.event_date)
      or (r.plate is not null and r.plate !~ '^[A-Z0-9]{2,20}$')
  ) then raise exception 'journey_invalid_import'; end if;
  if p_apply then
    perform pg_advisory_xact_lock(hashtextextended('journey_incident_import:' || v_source, 0));
  end if;

  with input as (
    select r.*, nullif(left(btrim(r.driver), 150), '') as reported_driver,
      nullif(left(btrim(r.indicator), 150), '') as event_indicator,
      case when p_kind = 'cargo_damage' and r.claim_status in ('I', 'G', 'G/A') then r.claim_status end as event_claim_status,
      nullif(left(btrim(r.loading_place), 250), '') as event_loading,
      nullif(left(btrim(r.unloading_place), 250), '') as event_unloading,
      nullif(left(btrim(r.comment), 1000), '') as event_comment, row_number() over (partition by upper(btrim(r.external_id)) order by r.row_no) as occurrence
    from jsonb_to_recordset(p_rows) as r(row_no integer, external_id text, event_date date, plate text, driver text, indicator text, comment text,
      claim_status text, loading_place text, unloading_place text)
  ), matches as materialized (
    select r.*, j.matches, j.driver_matches,
      (case when j.driver_matches = 1 then j.driver_id when j.matches = 1 then j.only_id end)::uuid as matched_id
    from input r
    cross join lateral (
      select count(*) as matches, min(t.id::text) as only_id,
        count(*) filter (where t.driver_match) as driver_matches,
        min(t.id::text) filter (where t.driver_match) as driver_id
      from (
        select candidate.id, public.journey_incident_driver_key(r.driver) in (
            public.journey_incident_driver_key(candidate.driver_name),
            public.journey_incident_driver_key(candidate.co_driver_name)
          ) as driver_match
        from public.journey_sheets candidate
        where candidate.truck_number = r.plate and candidate.ended_at is not null
          and r.event_date between (candidate.started_at at time zone 'Europe/Vilnius')::date
            and (candidate.ended_at at time zone 'Europe/Vilnius')::date
          and public.journey_report_editable(candidate)
      ) t
    ) j
  ), decisions as materialized (
    select m.*, coalesce(existing.source_id, btrim(m.external_id)) as canonical_id, case
      when m.occurrence > 1 then 'duplicate'
      when existing.journey_id is not null then case
        when existing.editable and (existing.occurred_on, existing.truck_number) = (m.event_date, m.plate)
          and (coalesce(m.event_indicator, existing.indicator), coalesce(m.event_comment, existing.comment),
            coalesce(m.reported_driver, existing.reported_driver), coalesce(m.event_claim_status, existing.claim_status),
            coalesce(m.event_loading, existing.loading_place), coalesce(m.event_unloading, existing.unloading_place))
            is distinct from (existing.indicator, existing.comment, existing.reported_driver,
              existing.claim_status, existing.loading_place, existing.unloading_place)
        then 'refresh_details' else 'duplicate' end
      when existing.source_id is not null and
        (existing.occurred_on, existing.truck_number) is distinct from (m.event_date, m.plate)
        then 'conflict'
      when m.plate is null then 'no_plate'
      when m.matches = 0 then 'no_trip'
      when m.matched_id is null then 'multiple_trips'
      else 'ready' end as decision
    from matches m
    left join lateral (
      select i.source_id, i.journey_id, i.occurred_on, i.truck_number, i.indicator, i.comment, i.reported_driver, i.claim_status, i.loading_place, i.unloading_place,
        public.journey_report_editable(j) as editable
      from public.journey_imported_incidents i
      left join public.journey_sheets j on j.id = i.journey_id
      where i.source = v_source and upper(i.source_id) = upper(btrim(m.external_id))
      order by (i.journey_id is not null) desc, i.source_id limit 1
    ) existing on true
  ), refreshed as (
    update public.journey_imported_incidents i
    set indicator = coalesce(d.event_indicator, i.indicator), comment = coalesce(d.event_comment, i.comment),
      reported_driver = coalesce(d.reported_driver, i.reported_driver),
      claim_status = coalesce(d.event_claim_status, i.claim_status),
      loading_place = coalesce(d.event_loading, i.loading_place), unloading_place = coalesce(d.event_unloading, i.unloading_place)
    from decisions d where p_apply and d.decision = 'refresh_details'
      and i.source = v_source and i.source_id = d.canonical_id
    returning i.source_id
  ), linked as (
    insert into public.journey_imported_incidents as stored (
      source, source_id, source_row, incident_type, occurred_on, truck_number, match_basis, candidate_journey_id,
      journey_id, indicator, comment, reported_driver, claim_status, loading_place, unloading_place
    )
    select v_source, d.canonical_id, d.row_no, p_kind, d.event_date, d.plate,
      case when d.driver_matches = 1 then 'plate_date_driver' else 'plate_date' end, d.matched_id, d.matched_id,
      d.event_indicator, d.event_comment, d.reported_driver, d.event_claim_status, d.event_loading, d.event_unloading
    from decisions d where p_apply and d.decision = 'ready'
    on conflict on constraint journey_imported_incidents_pkey do update set
      match_basis = excluded.match_basis, candidate_journey_id = excluded.candidate_journey_id,
      journey_id = excluded.journey_id, indicator = coalesce(excluded.indicator, stored.indicator),
      comment = coalesce(excluded.comment, stored.comment), reported_driver = coalesce(excluded.reported_driver, stored.reported_driver),
      claim_status = coalesce(excluded.claim_status, stored.claim_status),
      loading_place = coalesce(excluded.loading_place, stored.loading_place),
      unloading_place = coalesce(excluded.unloading_place, stored.unloading_place)
    where stored.journey_id is null and stored.incident_type = excluded.incident_type
      and (stored.occurred_on, stored.truck_number) is not distinct from (excluded.occurred_on, excluded.truck_number)
    returning stored.source_id, stored.journey_id
  ), increments as (
    select l.journey_id, count(*)::integer as quantity from linked l group by l.journey_id
  ), updated as (
    update public.journey_sheets j
    set traffic_accident_count = j.traffic_accident_count + case when p_kind = 'traffic_accident' then i.quantity else 0 end,
      cargo_defect_count = j.cargo_defect_count + case when p_kind = 'cargo_damage' then i.quantity else 0 end
    from increments i where j.id = i.journey_id
  )
  select jsonb_agg(jsonb_build_object('source_row', d.row_no, 'source_id', d.external_id, 'result', case
    when l.source_id is not null then 'imported'
    when f.source_id is not null then 'details_updated'
    when p_apply and d.decision = 'ready' then 'conflict'
    else d.decision end) order by d.row_no)
  into response
  from decisions d
  left join linked l on l.source_id = d.canonical_id and d.decision = 'ready'
  left join refreshed f on f.source_id = d.canonical_id and d.decision = 'refresh_details';
  return response;
end;
$$;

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
      coalesce(j.fuel_theft_count, 0) as fuel_thefts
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
      t.distance::numeric / case when c.crew_size > 1 then 1.5 else 1 end as distance,
      t.eco, t.orders, t.covered_days, t.calendar_days, t.blocks,
      t.accidents, t.defects, t.fuel_thefts, t.cargo_thefts,
      coalesce(c.driver_id::text, case when i.profile_count = 1 then i.profile_key
        when i.profile_count = 0 then 'name:' || c.driver_name_key
        else 'trip:' || t.id::text || ':' || c.driver_name_key end) as driver_key,
      c.driver_id is not null or i.profile_count <= 1 as has_identity
    from crew c join identities i using (driver_name_key)
    join trip_metrics t on t.id = c.id
  ), drivers as (
    select driver_key, (array_agg(driver_name order by last_day desc, id desc))[1] as driver_name,
      count(*) as trip_count, sum(days) as days, sum(distance) as distance,
      sum(eco * days) / nullif(sum(days) filter (where eco is not null), 0) as eco,
      sum(orders) as orders,
      sum(defects) as cargo_damage_count,
      sum(accidents) as traffic_accident_count,
      sum(accidents + defects + fuel_thefts + cargo_thefts + blocks) as incidents,
      sum(covered_days) as covered_days, sum(calendar_days) as calendar_days,
      sum(least(days, covered_days)) as order_days,
      bool_and(eco is not null) as has_eco, sum(covered_days) > 0 as has_orders,
      sum(covered_days) < sum(calendar_days) as orders_partial,
      bool_and(has_identity) as has_identity,
      bool_and(distance is not null and distance >= 0 and days is not null) as valid_trips
    from trip_scores group by driver_key
  ), raw_metrics as materialized (
    select d.driver_key, metric.name, metric.value
    from drivers d
    cross join lateral (values
      ('distance', d.distance::numeric / nullif(d.days, 0)),
      ('orders', d.orders::numeric / nullif(d.order_days, 0)),
      ('incidents', d.incidents * 100.0 / nullif(d.days, 0))
    ) metric(name, value)
    where d.valid_trips and d.has_identity
  ), benchmarks as (
    select name, percentile_cont(array[0.1, 0.9]::double precision[])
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
      max(points) filter (where name = 'orders') as order_score,
      100 - max(points) filter (where name = 'incidents') as incident_score
    from metric_scores group by driver_key
  ), components as (
    select d.*, m.distance_per_day, m.orders_per_day, m.incidents_per_100_days,
      m.distance_score, m.order_score, m.incident_score
    from drivers d left join driver_metrics m using (driver_key)
  ), scores as (
    select c.*, case when order_score is not null and has_eco then
      round(greatest(0, distance_score * 0.25 + eco * 0.50 + order_score * 0.25 - incidents * 5), 2)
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
      'blocks', t.blocks, 'orders', t.orders, 'covered_days', t.covered_days, 'calendar_days', t.calendar_days
    ) order by t.last_day desc, t.id) from trip_scores t where t.driver_key = p.driver_key) as trips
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

revoke all on function public.journey_driver_rating_data(date, text, integer, text[]) from public, anon, authenticated;

create or replace function public.journey_driver_rating(p_month date, p_mode text, p_page integer)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  report_modes text[] := public.journey_report_modes();
  personal boolean := cardinality(report_modes) = 0 and public.journey_driver_name() is not null;
begin
  if p_mode is null or p_mode not in ('car_transporter', 'truck')
    or (not personal and not (p_mode = any (report_modes))) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if personal then
    return jsonb_build_object('score',
      public.journey_driver_rating_data(p_month, p_mode, p_page, array[auth.uid()::text])->'score');
  end if;
  return public.journey_driver_rating_data(p_month, p_mode, p_page, null);
end;
$$;

notify pgrst, 'reload schema';
commit;
