begin;

create table public.journey_claims (
  id uuid primary key default gen_random_uuid(),
  journey_id uuid not null references public.journey_sheets(id) on delete cascade,
  claim_date date not null default ((now() at time zone 'Europe/Vilnius')::date),
  reason text not null check (char_length(btrim(reason)) between 1 and 250),
  amount_eur numeric(12,2) not null check (amount_eur between 0.01 and 9999999999.99),
  accident_number integer check (accident_number > 0),
  unique (journey_id, accident_number)
);

alter table public.journey_claims enable row level security;
revoke all on public.journey_claims from public, anon, authenticated;

create function public.journey_create_accident_claims()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if new.traffic_accident_count - old.traffic_accident_count > 5000 then
    raise exception 'journey_invalid_incident_counts';
  end if;
  insert into public.journey_claims (journey_id, reason, amount_eur, accident_number)
  select new.id, 'Eismo įvykis', 250, accident_number
  from generate_series(old.traffic_accident_count + 1, new.traffic_accident_count) accident_number
  on conflict (journey_id, accident_number) do nothing;
  return new;
end;
$$;

create function public.journey_incident_driver_key(p_name text)
returns text language sql immutable set search_path = ''
as $$
  select string_agg(word, ' ' order by word)
  from regexp_split_to_table(lower(btrim(p_name)), '[[:space:],]+') as word
  where word <> ''
$$;

create trigger journey_create_accident_claims after update of traffic_accident_count on public.journey_sheets
for each row when (new.traffic_accident_count > old.traffic_accident_count)
execute function public.journey_create_accident_claims();

create function public.journey_add_claim(
  p_id uuid, p_journey_id uuid, p_date date, p_reason text, p_amount numeric
)
returns uuid language plpgsql security definer set search_path = ''
as $$
begin
  if not exists (
    select from public.journey_sheets j where j.id = p_journey_id and public.journey_report_editable(j)
  ) then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if p_id is null or p_date is null or not isfinite(p_date) then raise exception 'journey_invalid_edit'; end if;
  insert into public.journey_claims (id, journey_id, claim_date, reason, amount_eur)
  values (p_id, p_journey_id, p_date, btrim(p_reason), p_amount)
  on conflict (id) do nothing;
  if not exists (select from public.journey_claims c where c.id = p_id and c.journey_id = p_journey_id)
    then raise exception 'journey_edit_conflict'; end if;
  return p_id;
end;
$$;

create function public.journey_claim_report(
  p_from date, p_to date, p_status text, p_driver text, p_truck text, p_journey_id uuid
)
returns table (
  id uuid, claim_date date, driver_name text, truck_number text,
  report_status text, reason text, amount_eur numeric
)
language sql stable security definer set search_path = ''
as $$
  select c.id, c.claim_date, j.driver_name, j.truck_number, s.status, c.reason, c.amount_eur
  from public.journey_claims c join public.journey_sheets j on j.id = c.journey_id
  cross join lateral (select case
    when j.ended_at is null then 'active'
    when j.report_approved_at is null then 'unapproved'
    else 'approved' end as status) s
  where public.journey_report_editable(j)
    and (c.accident_number is null or c.accident_number <= j.traffic_accident_count)
    and (p_journey_id is null or c.journey_id = p_journey_id)
    and (p_from is null or c.claim_date >= p_from)
    and (p_to is null or c.claim_date <= p_to)
    and (p_status is null or s.status = p_status)
    and (coalesce(btrim(p_driver), '') = '' or
      strpos(lower(j.driver_name), lower(btrim(p_driver))) > 0 or
      strpos(lower(coalesce(j.co_driver_name, '')), lower(btrim(p_driver))) > 0)
    and (coalesce(btrim(p_truck), '') = '' or
      strpos(j.truck_number, upper(regexp_replace(p_truck, '[[:space:]-]', '', 'g'))) > 0)
  order by c.claim_date desc, c.id desc
$$;

create function public.journey_import_incidents(p_kind text, p_rows jsonb, p_apply boolean)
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
    select r.*, row_number() over (partition by upper(btrim(r.external_id)) order by r.row_no) as occurrence
    from jsonb_to_recordset(p_rows) as r(row_no integer, external_id text, event_date date, plate text, driver text)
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
      when m.occurrence > 1 or existing.journey_id is not null then 'duplicate'
      when existing.source_id is not null and
        (existing.occurred_on, existing.truck_number) is distinct from (m.event_date, m.plate)
        then 'conflict'
      when m.plate is null then 'no_plate'
      when m.matches = 0 then 'no_trip'
      when m.matched_id is null then 'multiple_trips'
      else 'ready' end as decision
    from matches m
    left join lateral (
      select i.source_id, i.journey_id, i.occurred_on, i.truck_number
      from public.journey_imported_incidents i
      where i.source = v_source and upper(i.source_id) = upper(btrim(m.external_id))
      order by (i.journey_id is not null) desc, i.source_id limit 1
    ) existing on true
  ), linked as (
    insert into public.journey_imported_incidents as stored (
      source, source_id, source_row, incident_type, occurred_on, truck_number, match_basis, candidate_journey_id, journey_id
    )
    select v_source, d.canonical_id, d.row_no, p_kind, d.event_date, d.plate,
      case when d.driver_matches = 1 then 'plate_date_driver' else 'plate_date' end, d.matched_id, d.matched_id
    from decisions d where p_apply and d.decision = 'ready'
    on conflict on constraint journey_imported_incidents_pkey do update set
      match_basis = excluded.match_basis, candidate_journey_id = excluded.candidate_journey_id,
      journey_id = excluded.journey_id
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
    when p_apply and d.decision = 'ready' then 'conflict'
    else d.decision end) order by d.row_no)
  into response
  from decisions d left join linked l on l.source_id = d.canonical_id and d.decision = 'ready';
  return response;
end;
$$;

revoke all on function public.journey_create_accident_claims(), public.journey_incident_driver_key(text),
  public.journey_add_claim(uuid, uuid, date, text, numeric),
  public.journey_claim_report(date, date, text, text, text, uuid),
  public.journey_import_incidents(text, jsonb, boolean) from public, anon, authenticated;
grant execute on function public.journey_add_claim(uuid, uuid, date, text, numeric),
  public.journey_claim_report(date, date, text, text, text, uuid),
  public.journey_import_incidents(text, jsonb, boolean) to authenticated;

notify pgrst, 'reload schema';
commit;
