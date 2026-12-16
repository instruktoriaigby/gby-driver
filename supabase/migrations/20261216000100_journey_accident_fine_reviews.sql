begin;

alter table public.journey_sheets add column accident_review_version bigint not null default 0;

-- A decrease or manual correction can change which accident a numbered slot represents.
create function public.journey_version_manual_accidents()
returns trigger language plpgsql set search_path = ''
as $$
begin
  if new.traffic_accident_count < old.traffic_accident_count
    or (new.incident_details->'traffic_accident') is distinct from (old.incident_details->'traffic_accident')
  then new.accident_review_version := old.accident_review_version + 1; end if;
  return new;
end;
$$;
create trigger journey_version_manual_accidents before update of traffic_accident_count, incident_details
  on public.journey_sheets for each row execute function public.journey_version_manual_accidents();

-- Preserve the existing import-size guard, without creating an automatic charge.
create or replace function public.journey_create_accident_claims()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if new.traffic_accident_count - old.traffic_accident_count > 5000 then
    raise exception 'journey_invalid_incident_counts';
  end if;
  return new;
end;
$$;

create table public.journey_accident_fine_reviews (
  journey_id uuid not null references public.journey_sheets(id) on delete cascade,
  event_key jsonb not null,
  decision text not null check (decision in ('approved', 'rejected', 'no_fine')),
  driver_key text,
  amount_eur numeric(12,2),
  reviewed_by uuid not null,
  reviewed_at timestamptz not null,
  primary key (journey_id, event_key),
  check ((decision = 'approved' and driver_key is not null and amount_eur is not null
    and amount_eur between 0.01 and 9999999999.99)
    or (decision <> 'approved' and amount_eur is null and driver_key is null))
);
alter table public.journey_accident_fine_reviews enable row level security;
revoke all on public.journey_accident_fine_reviews from public, anon, authenticated;

create view public.journey_traffic_accident_events as
select j.id as journey_id, events.*
from public.journey_sheets j
cross join lateral (
  with imported as materialized (
    select i.source, i.source_id, i.occurred_on, i.indicator, i.comment, i.reported_driver
    from public.journey_imported_incidents i
    where i.journey_id = j.id and i.incident_type = 'traffic_accident'
    order by i.occurred_on desc, i.source, i.source_id
    limit greatest(0, j.traffic_accident_count)
  ), manual as (
    select n.position, j.incident_details->'traffic_accident'->(n.position - 1) as details
    from generate_series(1, j.traffic_accident_count - (select count(*)::integer from imported)) n(position)
  )
  select jsonb_build_array('import', i.source, i.source_id) as event_key,
    i.occurred_on, true as recorded_date, i.source_id, i.indicator, i.comment, i.reported_driver,
    public.journey_incident_driver_key(regexp_replace(btrim(i.reported_driver), '_[0-9]{4}$', '')) as reported_driver_key
  from imported i
  union all
  select jsonb_build_array('manual', j.accident_review_version, m.position),
    coalesce((m.details->>'date')::date, (coalesce(j.ended_at, j.started_at) at time zone 'Europe/Vilnius')::date),
    m.details->>'date' is not null, null, m.details->>'indicator', m.details->>'comment', null, null
  from manual m
) events
where j.traffic_accident_count > 0;
revoke all on public.journey_traffic_accident_events from public, anon, authenticated;

create function public.journey_set_accident_fine(
  p_journey_id uuid, p_event_key jsonb, p_decision text, p_driver_key text, p_amount_eur numeric, p_expected timestamptz
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  current_review timestamptz;
  event public.journey_traffic_accident_events;
begin
  perform from public.journey_sheets j where j.id = p_journey_id and public.journey_report_editable(j) for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  select * into event from public.journey_traffic_accident_events e
    where e.journey_id = p_journey_id and e.event_key = p_event_key;
  if not found then raise exception 'journey_edit_conflict'; end if;
  select r.reviewed_at into current_review from public.journey_accident_fine_reviews r
    where r.journey_id = p_journey_id and r.event_key = p_event_key;
  if current_review is distinct from p_expected then raise exception 'journey_edit_conflict'; end if;
  if p_decision is null or p_decision not in ('approved', 'rejected', 'no_fine')
    or (p_decision = 'approved' and (
      p_amount_eur is null or p_amount_eur not between 0.01 and 9999999999.99 or p_amount_eur <> round(p_amount_eur, 2)
      or not exists (select from public.journey_incident_crew c
        where c.journey_id = p_journey_id and c.incident_name_key = p_driver_key)
      or (event.reported_driver_key is not null and p_driver_key <> event.reported_driver_key
        and exists (select from public.journey_incident_crew c
          where c.journey_id = p_journey_id and c.incident_name_key = event.reported_driver_key))
    )) then raise exception 'journey_invalid_edit'; end if;
  insert into public.journey_accident_fine_reviews as r
    (journey_id, event_key, decision, driver_key, amount_eur, reviewed_by, reviewed_at)
  values (p_journey_id, p_event_key, p_decision, case when p_decision = 'approved' then p_driver_key end,
    case when p_decision = 'approved' then p_amount_eur end, auth.uid(), clock_timestamp())
  on conflict (journey_id, event_key) do update set
    decision = excluded.decision, driver_key = excluded.driver_key, amount_eur = excluded.amount_eur,
    reviewed_by = excluded.reviewed_by, reviewed_at = excluded.reviewed_at;
end;
$$;

create or replace function public.journey_claim_report(
  p_from date, p_to date, p_status text, p_driver text, p_truck text, p_journey_id uuid
)
returns table (id uuid, claim_date date, driver_name text, truck_number text,
  report_status text, reason text, amount_eur numeric)
language sql stable security definer set search_path = ''
as $$
  select c.id, c.claim_date, j.driver_name, j.truck_number, s.status, c.reason, c.amount_eur
  from public.journey_claims c join public.journey_sheets j on j.id = c.journey_id
  cross join lateral (select case when j.ended_at is null then 'active'
    when j.report_approved_at is null then 'unapproved' else 'approved' end as status) s
  where public.journey_report_editable(j) and c.accident_number is null
    and (p_journey_id is null or c.journey_id = p_journey_id)
    and (p_from is null or c.claim_date >= p_from) and (p_to is null or c.claim_date <= p_to)
    and (p_status is null or s.status = p_status)
    and (coalesce(btrim(p_driver), '') = '' or strpos(lower(j.driver_name), lower(btrim(p_driver))) > 0
      or strpos(lower(coalesce(j.co_driver_name, '')), lower(btrim(p_driver))) > 0)
    and (coalesce(btrim(p_truck), '') = '' or strpos(j.truck_number, upper(regexp_replace(p_truck, '[[:space:]-]', '', 'g'))) > 0)
  order by c.claim_date desc, c.id desc
$$;

create function public.journey_claim_review_report(
  p_from date, p_to date, p_status text, p_driver text, p_truck text, p_journey_id uuid
)
returns table (claim_date date, driver_name text, truck_number text, report_status text, reason text,
  amount_eur numeric, review jsonb)
language sql stable security definer set search_path = ''
as $$
  select a.claim_date, a.driver_name, a.truck_number, a.report_status, a.reason, a.amount_eur, a.review
  from (
    select c.claim_date, c.driver_name, c.truck_number, c.report_status, c.reason, c.amount_eur, null::jsonb as review,
      c.id::text as sort_key
    from public.journey_claim_report(p_from, p_to, p_status, p_driver, p_truck, p_journey_id) c
    union all
    select e.occurred_on, coalesce(liable.driver_name, e.reported_driver, j.driver_name), j.truck_number, s.status,
      null, r.amount_eur, jsonb_build_object('journey_id', e.journey_id, 'event_key', e.event_key,
        'source_id', e.source_id, 'indicator', e.indicator, 'comment', e.comment, 'recorded_date', e.recorded_date,
        'decision', r.decision, 'reviewed_at', r.reviewed_at, 'driver_key', r.driver_key,
        'drivers', coalesce(crew.drivers, '[]'::jsonb)), j.id::text || e.event_key::text
    from public.journey_traffic_accident_events e join public.journey_sheets j on j.id = e.journey_id
    left join public.journey_accident_fine_reviews r on r.journey_id = e.journey_id and r.event_key = e.event_key
    left join lateral (select c.driver_name from public.journey_incident_crew c
      where c.journey_id = j.id and c.incident_name_key = r.driver_key order by c.driver_name limit 1) liable on true
    cross join lateral (select case when j.ended_at is null then 'active'
      when j.report_approved_at is null then 'unapproved' else 'approved' end as status) s
    cross join lateral (
      select jsonb_agg(jsonb_build_object('key', c.incident_name_key, 'name', c.driver_name)
        order by c.driver_name) as drivers
      from public.journey_incident_crew c
      where c.journey_id = j.id and c.incident_name_key is not null
        and (c.incident_name_key = e.reported_driver_key or not exists (
          select from public.journey_incident_crew known where known.journey_id = j.id
            and known.incident_name_key = e.reported_driver_key))
    ) crew
    where public.journey_report_editable(j)
      and (p_journey_id is null or j.id = p_journey_id)
      and (p_from is null or e.occurred_on >= p_from) and (p_to is null or e.occurred_on <= p_to)
      and (p_status is null or s.status = p_status)
      and (coalesce(btrim(p_driver), '') = '' or strpos(lower(j.driver_name), lower(btrim(p_driver))) > 0
        or strpos(lower(coalesce(j.co_driver_name, '')), lower(btrim(p_driver))) > 0
        or strpos(lower(coalesce(e.reported_driver, '')), lower(btrim(p_driver))) > 0)
      and (coalesce(btrim(p_truck), '') = '' or strpos(j.truck_number, upper(regexp_replace(p_truck, '[[:space:]-]', '', 'g'))) > 0)
  ) a order by a.claim_date desc, a.sort_key
$$;

do $$
declare
  dossier text := pg_get_functiondef('public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure);
  legacy_dossier text := pg_get_functiondef('public.journey_driver_dossier(uuid)'::regprocedure);
  legacy constant text := '(c.accident_number is null or c.accident_number <= j.traffic_accident_count)';
  output_key constant text := '''claim_entries'', coalesce(';
  fine_scope constant text := 'and (not own_report or e.recorded_by = auth.uid())';
begin
  if strpos(dossier, legacy) = 0 or strpos(dossier, output_key) = 0 or strpos(dossier, fine_scope) = 0 then
    raise exception 'journey_dossier_accident_review_source_not_found';
  end if;
  dossier := replace(dossier, legacy, 'c.accident_number is null');
  if strpos(legacy_dossier, legacy) > 0 then
    execute replace(legacy_dossier, legacy, 'c.accident_number is null');
  end if;
  dossier := replace(dossier, fine_scope, $sql$and e.approved_at is not null and exists (
      select from driver_assignments a join public.journey_incident_crew c using (journey_id)
      where a.journey_id = j.id and c.driver_id = e.recorded_by and c.incident_name_key = any (a.incident_keys)
    )$sql$);
  execute replace(dossier, output_key, $sql$'accident_fine_reviews', coalesce((
      select jsonb_agg(jsonb_build_object('occurred_on', e.occurred_on, 'recorded_date', e.recorded_date,
        'source_id', e.source_id, 'decision', r.decision, 'amount_eur', r.amount_eur)
        order by e.occurred_on desc, e.journey_id, e.event_key)
      from driver_assignments a join public.journey_traffic_accident_events e using (journey_id)
      left join public.journey_accident_fine_reviews r on r.journey_id = e.journey_id and r.event_key = e.event_key
      where not own_report and e.occurred_on between year_start and last_day
        and case when r.decision = 'approved' then r.driver_key = any (a.incident_keys)
          else exists (select from public.journey_incident_history h where h.journey_id = e.journey_id
            and h.kind = 'traffic_accident' and h.source_id is not distinct from e.source_id
            and (h.driver_name_key is null or h.driver_name_key = any (a.incident_keys))) end
    ), '[]'::jsonb),
    'claim_entries', coalesce($sql$);
end;
$$;

revoke all on function public.journey_version_manual_accidents(),
  public.journey_set_accident_fine(uuid,jsonb,text,text,numeric,timestamptz),
  public.journey_claim_review_report(date,date,text,text,text,uuid) from public, anon, authenticated;
grant execute on function public.journey_set_accident_fine(uuid,jsonb,text,text,numeric,timestamptz),
  public.journey_claim_review_report(date,date,text,text,text,uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
