begin;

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
      legacy_id text,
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
      where i.source = v_source and (
        upper(i.source_id) = upper(btrim(m.external_id))
        or (p_kind = 'traffic_accident' and m.external_id ~* '^ACC[ -]*[0-9]+$' and m.legacy_id ~ '^[0-9]+$'
          and i.source_id = m.legacy_id and (i.occurred_on, i.truck_number) = (m.event_date, m.plate))
      )
      order by (upper(i.source_id) = upper(btrim(m.external_id))) desc, (i.journey_id is not null) desc, i.source_id limit 1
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

notify pgrst, 'reload schema';
commit;
