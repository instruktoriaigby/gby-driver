begin;

alter table public.journey_sheets
  add column incident_details jsonb not null default '{}'::jsonb;

alter table public.journey_imported_incidents
  add column indicator text check (char_length(indicator) <= 150),
  add column comment text check (char_length(comment) <= 1000),
  add column reported_driver text check (char_length(reported_driver) <= 150);

create view public.journey_incident_history as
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
      ) then events.reported_driver_key end as driver_name_key
from public.journey_sheets j
cross join lateral (values
  ('fuel_theft', j.fuel_theft_count),
  ('traffic_accident', j.traffic_accident_count),
  ('cargo_damage', j.cargo_defect_count)
) counts(kind, quantity)
cross join lateral (
  with imported as materialized (
    select i.occurred_on, i.indicator, i.comment, i.reported_driver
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
    public.journey_incident_driver_key(regexp_replace(btrim(i.reported_driver), '_[0-9]{4}$', '')) as reported_driver_key
  from imported i
  union all
  select coalesce((m.details->>'date')::date, m.trip_date),
    1::bigint, m.details->>'indicator', m.details->>'comment', m.details->>'date' is not null, null
  from manual m
  union all
  select r.trip_date, undocumented.quantity, null, null, false, null
  from remaining r cross join lateral (select r.quantity - (select count(*) from manual) as quantity) undocumented
  where undocumented.quantity > 0
) events
where counts.quantity > 0;

revoke all on public.journey_incident_history from public, anon, authenticated;

create view public.journey_incident_crew as
select j.id as journey_id, fleet.mode, crew.driver_id, crew.driver_name, crew.is_primary,
  lower(regexp_replace(regexp_replace(btrim(crew.driver_name), '_[0-9]{4}$', ''),
    '[[:space:]]+', ' ', 'g')) as name_key,
  public.journey_incident_driver_key(regexp_replace(btrim(crew.driver_name), '_[0-9]{4}$', '')) as incident_name_key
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
) crew;

revoke all on public.journey_incident_crew from public, anon, authenticated;

create function public.journey_annual_incidents(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  subject public.journey_sheets;
  actor uuid := auth.uid();
  today date := (statement_timestamp() at time zone 'Europe/Vilnius')::date;
  year_start date;
  year_end date;
  driver_name text;
  subject_name_key text;
  subject_mode text;
  subject_driver uuid;
  visible_modes text[];
  name_matches bigint;
  result jsonb;
begin
  select j.* into subject from public.journey_sheets j
  where j.id = p_id and (
    public.journey_report_editable(j) or public.journey_can_review_trip(j.id)
    or public.journey_assigned_to_me(j.id)
  );
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  visible_modes := case
    when public.journey_report_editable(subject) then public.journey_report_modes()
    when public.journey_can_review_trip(p_id) then public.journey_expense_approval_modes()
    else array['car_transporter', 'truck'] end;

  select c.driver_id, c.driver_name, c.name_key, c.mode
    into subject_driver, driver_name, subject_name_key, subject_mode
  from public.journey_incident_crew c
  where c.journey_id = p_id and (case
    when public.journey_report_editable(subject) or public.journey_can_review_trip(p_id)
      then c.is_primary else c.driver_id = actor end);

  year_start := date_trunc('year', coalesce((subject.ended_at at time zone 'Europe/Vilnius')::date, today))::date;
  year_end := least(today, (year_start + interval '1 year - 1 day')::date);
  if subject_driver is null then
    select count(distinct c.driver_id), min(c.driver_id::text)::uuid into name_matches, subject_driver
    from public.journey_incident_crew c
    where c.mode = subject_mode and c.name_key = subject_name_key and c.driver_id is not null;
    if name_matches <> 1 then subject_driver := null; end if;
  end if;

  with events as materialized (
    select h.kind, h.occurred_on, h.quantity, h.indicator, h.comment, h.recorded_date
    from public.journey_incident_history h
    where h.occurred_on between year_start and year_end and exists (
      select from public.journey_incident_crew c
      where c.journey_id = h.journey_id and c.mode = any (visible_modes)
        and (h.driver_name_key is null or h.driver_name_key = c.incident_name_key) and (
        c.driver_id = subject_driver
        or (c.driver_id is null and c.mode = subject_mode and c.name_key = subject_name_key and not exists (
          select from public.journey_incident_crew other
          where other.mode = subject_mode and other.name_key = subject_name_key
            and other.driver_id <> subject_driver
        ))
      )
    )
  )
  select jsonb_build_object(
    'driver_name', driver_name,
    'year', extract(year from year_start)::integer,
    'fuel_theft_count', coalesce(sum(e.quantity) filter (where e.kind = 'fuel_theft'), 0),
    'traffic_accident_count', coalesce(sum(e.quantity) filter (where e.kind = 'traffic_accident'), 0),
    'cargo_defect_count', coalesce(sum(e.quantity) filter (where e.kind = 'cargo_damage'), 0),
    'events', coalesce(jsonb_agg(to_jsonb(e) order by e.occurred_on desc, e.kind, e.indicator, e.comment), '[]'::jsonb),
    'manual_details', case when public.journey_report_editable(subject) then subject.incident_details end,
    'trip_in_year', coalesce((subject.ended_at at time zone 'Europe/Vilnius')::date, today) between year_start and year_end
  ) into result from events e;
  return result;
end;
$$;

create function public.journey_annual_accident_alerts(p_years integer[])
returns table (year integer, driver_name text, accident_count bigint)
language sql stable security definer set search_path = ''
as $$
  with crew as materialized (
    select c.*
    from public.journey_incident_crew c
    where c.mode = any (public.journey_report_modes())
  ), names as (
    select c.mode, c.name_key, min(c.driver_id::text) as driver_key
    from crew c group by c.mode, c.name_key having count(distinct c.driver_id) = 1
  ), identities as (
    select c.journey_id, c.driver_name, c.incident_name_key,
      coalesce(c.driver_id::text, n.driver_key, c.mode || ':' || c.name_key) as driver_key
    from crew c left join names n using (mode, name_key)
  ), assignments as (
    select a.journey_id, a.driver_key, min(a.driver_name) as driver_name,
      array_agg(distinct a.incident_name_key) as name_keys
    from identities a group by a.journey_id, a.driver_key
  )
  select extract(year from h.occurred_on)::integer, (array_agg(a.driver_name order by h.occurred_on desc, a.driver_name))[1],
    sum(h.quantity)
  from assignments a join public.journey_incident_history h using (journey_id)
  where h.kind = 'traffic_accident' and extract(year from h.occurred_on)::integer = any (p_years)
    and (h.driver_name_key is null or h.driver_name_key = any (a.name_keys))
    and h.occurred_on <= (statement_timestamp() at time zone 'Europe/Vilnius')::date
  group by 1, a.driver_key
  having sum(h.quantity) >= 3
  order by 1 desc, 2, 3 desc
$$;

create function public.journey_save_incidents_with_details(
  p_id uuid, p_fuel_theft_count integer, p_traffic_accident_count integer, p_cargo_defect_count integer,
  p_fuel_stolen_liters numeric, p_expected jsonb, p_details jsonb, p_expected_details jsonb
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  current_details jsonb;
  details jsonb;
begin
  select j.incident_details into current_details from public.journey_sheets j
  where j.id = p_id and public.journey_report_editable(j) for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  if jsonb_typeof(p_details) is distinct from 'object' or exists (
    select from jsonb_each(p_details) item(kind, value)
    where item.kind not in ('fuel_theft', 'traffic_accident', 'cargo_damage')
      or jsonb_typeof(item.value) is distinct from 'array'
  ) then raise exception 'journey_invalid_incident_counts'; end if;

  if exists (
    select from jsonb_each(p_details) item(kind, entries)
    cross join lateral jsonb_array_elements(item.entries) d(value)
    where jsonb_typeof(d.value) is distinct from 'object'
      or (d.value->>'date' is not null and ((d.value->>'date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        or not isfinite((d.value->>'date')::date)))
      or char_length(d.value->>'indicator') > 150 or char_length(d.value->>'comment') > 1000
  ) then raise exception 'journey_invalid_incident_counts'; end if;

  with entries as (
    select item.kind, jsonb_agg(clean.value order by d.position) as value
    from jsonb_each(p_details) item(kind, entries)
    cross join lateral jsonb_array_elements(item.entries) with ordinality d(value, position)
    cross join lateral (select jsonb_strip_nulls(jsonb_build_object(
      'date', d.value->>'date',
      'indicator', nullif(btrim(d.value->>'indicator'), ''),
      'comment', nullif(btrim(d.value->>'comment'), '')
    )) as value) clean
    where clean.value <> '{}'::jsonb
    group by item.kind
  )
  select coalesce(jsonb_object_agg(e.kind, e.value), '{}'::jsonb) into details
  from entries e;

  if current_details is distinct from p_expected_details and current_details is distinct from details then
    raise exception 'journey_edit_conflict';
  end if;

  perform public.journey_save_incident_counts(p_id, p_fuel_theft_count, p_traffic_accident_count,
    p_cargo_defect_count, p_fuel_stolen_liters, p_expected);
  if exists (
    select from (values ('fuel_theft', p_fuel_theft_count), ('traffic_accident', p_traffic_accident_count),
      ('cargo_damage', p_cargo_defect_count)) v(kind, quantity)
    where jsonb_array_length(details->v.kind) > greatest(0, v.quantity - (
      select count(*) from public.journey_imported_incidents i
      where i.journey_id = p_id and i.incident_type = v.kind
    ))
  ) then raise exception 'journey_manual_incident_details_exceed_count'; end if;

  update public.journey_sheets set incident_details = details
  where id = p_id and incident_details is distinct from details;
end;
$$;

revoke all on function public.journey_annual_incidents(uuid), public.journey_annual_accident_alerts(integer[]),
  public.journey_save_incidents_with_details(uuid, integer, integer, integer, numeric, jsonb, jsonb, jsonb)
from public, anon, authenticated;
grant execute on function public.journey_annual_incidents(uuid), public.journey_annual_accident_alerts(integer[]),
  public.journey_save_incidents_with_details(uuid, integer, integer, integer, numeric, jsonb, jsonb, jsonb)
to authenticated;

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
      nullif(left(btrim(r.comment), 1000), '') as event_comment, row_number() over (partition by upper(btrim(r.external_id)) order by r.row_no) as occurrence
    from jsonb_to_recordset(p_rows) as r(row_no integer, external_id text, event_date date, plate text, driver text, indicator text, comment text)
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
            coalesce(m.reported_driver, existing.reported_driver))
            is distinct from (existing.indicator, existing.comment, existing.reported_driver)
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
      select i.source_id, i.journey_id, i.occurred_on, i.truck_number, i.indicator, i.comment, i.reported_driver,
        public.journey_report_editable(j) as editable
      from public.journey_imported_incidents i
      left join public.journey_sheets j on j.id = i.journey_id
      where i.source = v_source and upper(i.source_id) = upper(btrim(m.external_id))
      order by (i.journey_id is not null) desc, i.source_id limit 1
    ) existing on true
  ), refreshed as (
    update public.journey_imported_incidents i
    set indicator = coalesce(d.event_indicator, i.indicator), comment = coalesce(d.event_comment, i.comment),
      reported_driver = coalesce(d.reported_driver, i.reported_driver)
    from decisions d where p_apply and d.decision = 'refresh_details'
      and i.source = v_source and i.source_id = d.canonical_id
    returning i.source_id
  ), linked as (
    insert into public.journey_imported_incidents as stored (
      source, source_id, source_row, incident_type, occurred_on, truck_number, match_basis, candidate_journey_id,
      journey_id, indicator, comment, reported_driver
    )
    select v_source, d.canonical_id, d.row_no, p_kind, d.event_date, d.plate,
      case when d.driver_matches = 1 then 'plate_date_driver' else 'plate_date' end, d.matched_id, d.matched_id,
      d.event_indicator, d.event_comment, d.reported_driver
    from decisions d where p_apply and d.decision = 'ready'
    on conflict on constraint journey_imported_incidents_pkey do update set
      match_basis = excluded.match_basis, candidate_journey_id = excluded.candidate_journey_id,
      journey_id = excluded.journey_id, indicator = coalesce(excluded.indicator, stored.indicator),
      comment = coalesce(excluded.comment, stored.comment), reported_driver = coalesce(excluded.reported_driver, stored.reported_driver)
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

notify pgrst, 'reload schema';
commit;
