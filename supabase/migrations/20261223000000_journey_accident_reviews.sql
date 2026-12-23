begin;

-- A reviewed accident belongs to an account, without inventing a journey or changing trip totals.
create table if not exists public.journey_accident_reviews (
  source_id text primary key,
  occurred_on date not null,
  truck_number text,
  reported_driver text,
  indicator text,
  comment text,
  reason text not null check (reason in ('no_trip','multiple_trips','conflict')),
  decision text not null check (decision in ('assign','reject')),
  driver_id uuid references public.profiles(id),
  driver_name text,
  mode text,
  reviewed_by uuid not null,
  reviewed_at timestamptz not null default clock_timestamp(),
  check ((decision = 'assign') = (driver_id is not null)),
  check (decision <> 'assign' or (mode is not null and driver_name is not null))
);
alter table public.journey_accident_reviews enable row level security;
revoke all on public.journey_accident_reviews from public, anon, authenticated;
create index if not exists journey_accident_reviews_driver on public.journey_accident_reviews(driver_id, occurred_on)
  where decision = 'assign';

create or replace function public.journey_import_incidents(p_kind text, p_rows jsonb, p_apply boolean)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_source text;
  v_count integer;
  response jsonb;
begin
  if coalesce(cardinality(public.journey_report_modes()),0) = 0 then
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

  if p_apply and p_kind = 'traffic_accident' and exists (
    select from jsonb_to_recordset(p_rows) r(review_action text, review_driver uuid)
    where r.review_action = 'assign' and not exists (
      select from public.journey_dossier_drivers() d where d.driver_id = r.review_driver
    )
  ) then raise exception 'journey_review_driver_invalid'; end if;

  with input as (
    select r.*, nullif(left(btrim(r.driver), 150), '') as reported_driver,
      nullif(left(btrim(r.indicator), 150), '') as event_indicator,
      case when p_kind = 'cargo_damage' and r.claim_status in ('I', 'G', 'G/A') then r.claim_status end as event_claim_status,
      nullif(left(btrim(r.loading_place), 250), '') as event_loading,
      nullif(left(btrim(r.unloading_place), 250), '') as event_unloading,
      nullif(left(btrim(r.comment), 1000), '') as event_comment, row_number() over (partition by upper(btrim(r.external_id)) order by r.row_no) as occurrence
    from jsonb_to_recordset(p_rows) as r(row_no integer, external_id text, event_date date, plate text, driver text, indicator text, comment text,
      legacy_id text, review_action text, review_driver uuid, preview_result text, review_version timestamptz,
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
  ), classified as materialized (
    select m.*, review.reviewed_at as previous_version,
      coalesce(existing.source_id, btrim(m.external_id)) as canonical_id, case
      when m.occurrence > 1 then 'duplicate'
      when review.source_id is not null then case
        when (review.occurred_on, review.truck_number, review.reported_driver)
          is not distinct from (m.event_date, m.plate, m.reported_driver)
          then case when review.decision = 'reject' then 'rejected' else 'duplicate' end
        when review.mode is not null and not (review.mode = any(public.journey_report_modes())) then 'duplicate'
        else 'conflict' end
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
    left join public.journey_accident_reviews review on p_kind = 'traffic_accident'
      and review.source_id = upper(btrim(m.external_id))
  ), decisions as materialized (
    select c.*, case when p_kind = 'traffic_accident' and c.decision in ('no_trip','multiple_trips','conflict')
      and c.preview_result = c.decision and c.review_version is not distinct from c.previous_version
      and c.review_action in ('assign','reject') then c.review_action end as approved_action
    from classified c
  ), reviewed as (
    insert into public.journey_accident_reviews as saved
      (source_id, occurred_on, truck_number, reported_driver, indicator, comment, reason, decision,
       driver_id, driver_name, mode, reviewed_by)
    select upper(btrim(d.external_id)), d.event_date, d.plate, d.reported_driver, d.event_indicator,
      d.event_comment, d.decision, d.approved_action, a.driver_id, a.driver_name, a.mode, auth.uid()
    from decisions d left join public.journey_dossier_drivers() a
      on d.approved_action = 'assign' and a.driver_id = d.review_driver
    where p_apply and d.approved_action is not null
    on conflict (source_id) do update set
      occurred_on = excluded.occurred_on, truck_number = excluded.truck_number,
      reported_driver = excluded.reported_driver, indicator = excluded.indicator, comment = excluded.comment,
      reason = excluded.reason, decision = excluded.decision, driver_id = excluded.driver_id,
      driver_name = excluded.driver_name, mode = excluded.mode, reviewed_at = excluded.reviewed_at,
      reviewed_by = excluded.reviewed_by
    returning saved.source_id, saved.decision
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
      and (p_kind <> 'traffic_accident' or coalesce(d.preview_result,'ready') = 'ready')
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
  select jsonb_agg(jsonb_build_object('source_row', d.row_no, 'source_id', d.external_id,
    'review_version', d.previous_version, 'result', case
    when rv.decision = 'assign' then 'assigned'
    when rv.decision = 'reject' then 'rejected'
    when l.source_id is not null then 'imported'
    when f.source_id is not null then 'details_updated'
    when p_apply and d.decision = 'ready' then 'conflict'
    else d.decision end) order by d.row_no)
  into response
  from decisions d
  left join reviewed rv on rv.source_id = upper(btrim(d.external_id)) and d.approved_action is not null
  left join linked l on l.source_id = d.canonical_id and d.decision = 'ready'
  left join refreshed f on f.source_id = d.canonical_id and d.decision = 'refresh_details';
  return response;
end;
$$;


create or replace function public.journey_annual_driver_warnings(p_years integer[])
returns jsonb language sql stable security definer set search_path = ''
as $$
  with access as (
    select public.journey_report_modes() as report_modes,
      public.journey_expense_approval_modes() as review_modes,
      public.journey_driver_name() is not null as can_drive
  ), crew as materialized (
    select c.*
    from public.journey_incident_crew c cross join access a
    where c.mode = any (a.report_modes || a.review_modes) or a.can_drive
  ), linked_names as (
    select c.mode, c.name_key, min(c.driver_id::text)::uuid as driver_id
    from crew c group by c.mode, c.name_key having count(distinct c.driver_id) = 1
  ), identified as materialized (
    select c.*, coalesce(c.driver_id, n.driver_id) as account_id,
      coalesce(c.driver_id::text, n.driver_id::text, c.mode || ':' || c.name_key) as driver_key
    from crew c left join linked_names n using (mode, name_key)
  ), visible as materialized (
    select i.* from identified i cross join access a
    where i.mode = any (a.report_modes || a.review_modes)
      or (a.can_drive and i.account_id = auth.uid())
  ), assignments as (
    select v.journey_id, v.driver_key, v.account_id, min(v.driver_name) as driver_name,
      array_agg(distinct v.incident_name_key) as incident_keys
    from visible v group by v.journey_id, v.driver_key, v.account_id
  ), unique_names as (
    select i.name_key, min(i.driver_key) as driver_key
    from identified i group by i.name_key having count(distinct i.driver_key) = 1
  ), aliases as (
    select u.driver_key, array_agg(u.name_key) as name_keys from unique_names u group by u.driver_key
  ), trip_counts as (
    select extract(year from h.occurred_on)::integer as year, a.driver_key, a.account_id as driver_id,
      (array_agg(a.driver_name order by h.occurred_on desc, a.driver_name))[1] as driver_name,
      coalesce(sum(h.quantity) filter (where h.kind = 'traffic_accident'), 0) as traffic_accident_count,
      coalesce(sum(h.quantity) filter (where h.kind = 'cargo_damage'), 0) as cargo_defect_count
    from assignments a join public.journey_incident_history h using (journey_id)
    where h.kind in ('traffic_accident', 'cargo_damage')
      and extract(year from h.occurred_on)::integer = any (p_years)
      and (h.driver_name_key is null or h.driver_name_key = any (a.incident_keys))
      and h.occurred_on <= (statement_timestamp() at time zone 'Europe/Vilnius')::date
    group by 1, a.driver_key, a.account_id
  ), combined as (
    select * from trip_counts
    union all
    select extract(year from r.occurred_on)::integer, r.driver_id::text, r.driver_id, r.driver_name, 1, 0
    from public.journey_accident_reviews r cross join access a
    where r.decision = 'assign' and extract(year from r.occurred_on)::integer = any(p_years)
      and r.occurred_on <= (statement_timestamp() at time zone 'Europe/Vilnius')::date
      and (r.mode = any(a.report_modes || a.review_modes) or (a.can_drive and r.driver_id = auth.uid()))
  ), counts as (
    select year, driver_key, driver_id, min(driver_name) as driver_name,
      sum(traffic_accident_count) as traffic_accident_count, sum(cargo_defect_count) as cargo_defect_count
    from combined group by year, driver_key, driver_id
  )
  select coalesce(jsonb_agg(
    (to_jsonb(c) - 'driver_key') || jsonb_build_object('name_keys', coalesce(a.name_keys, '{}'::text[]))
    order by c.year desc, c.driver_name, c.driver_key
  ), '[]'::jsonb)
  from counts c left join aliases a using (driver_key)
  where c.traffic_accident_count >= 3 or c.cargo_defect_count >= 5
$$;

do $$
declare
  dossier text := pg_get_functiondef(
    'public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure
  );
  -- Extend the input of the existing projection. Older installations do not
  -- necessarily have the optional cargo client field or the same column order.
  pattern constant text := $rx$from\s+driver_assignments\s+(?:as\s+)?a\s+(?:inner\s+)?join\s+(?:public\.)?journey_incident_history\s+(?:as\s+)?h\s+using\s*\(\s*journey_id\s*\)$rx$;
begin
  if strpos(dossier, 'public.journey_accident_reviews') > 0 then return; end if;
  if dossier !~* pattern then
    raise exception 'journey_accident_review_history_join_not_found'
      using hint = 'Check the incident_entries query in public.journey_driver_dossier_report.';
  end if;
  execute regexp_replace(dossier, pattern, $sql$from (
      select history.*, assignment.incident_keys as crew_keys
      from driver_assignments assignment join public.journey_incident_history history using (journey_id)
      union all
      select event.*, null::text[]
      from public.journey_accident_reviews r join person s on s.driver_key = r.driver_id::text
      cross join lateral jsonb_populate_record(null::public.journey_incident_history,
        jsonb_build_object('kind', 'traffic_accident', 'occurred_on', r.occurred_on,
          'quantity', 1, 'indicator', r.indicator, 'comment', r.comment, 'recorded_date', true,
          'source_id', case when not own_report then r.source_id end)) event
      where r.decision = 'assign' and r.occurred_on between year_start and last_day
        and r.mode = any(modes) and (not own_report or r.driver_id = auth.uid())
    ) h cross join lateral (select h.crew_keys as incident_keys) a$sql$, 'i');
end;
$$;

notify pgrst, 'reload schema';
commit;
