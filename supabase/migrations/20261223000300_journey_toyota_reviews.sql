begin;

-- Excel row numbers change on export. Use the same five fields as the file reader.
create function public.journey_toyota_key(p_day date,p_plate text,p_kind text,p_place text,p_comment text)
returns bytea language sql stable set search_path = ''
as $$
  select sha256(convert_to(jsonb_build_array(p_day,p_plate,p_kind,p_place,p_comment)::text,'UTF8'))
$$;

create table public.journey_toyota_reviews (
  event_key bytea primary key,
  reported_driver text,
  decision text not null check (decision in ('assign','reject','waiting')),
  driver_id uuid references public.profiles(id),
  reviewed_by uuid not null,
  reviewed_at timestamptz not null default clock_timestamp(),
  check ((decision='assign') = (driver_id is not null))
);
alter table public.journey_toyota_reviews enable row level security;
revoke all on public.journey_toyota_reviews from public,anon,authenticated;
alter table public.journey_toyota_audit_register add column revision uuid not null default gen_random_uuid();

-- A manual assignment follows the account. Only a matching crew can earn a trip penalty.
create view public.journey_toyota_active as
select m.row_no,m.event_date,m.plate,m.kind,m.comment,m.place,
  case when d.decision='assign' then chosen.id else m.journey_id end as journey_id,
  d.driver_id
from public.journey_toyota_audit_register r
cross join lateral public.journey_match_toyota_audits(r.events) m
left join public.journey_toyota_reviews d
  on d.event_key=public.journey_toyota_key(m.event_date,m.plate,m.kind,m.place,m.comment)
left join lateral (
  select min(j.id::text)::uuid id
  from public.journey_sheets j
  where d.decision='assign' and j.truck_number=m.plate
    and public.journey_approval_mode(j)='car_transporter'
    and m.event_date between (j.started_at at time zone 'Europe/Vilnius')::date
      and (coalesce(j.ended_at,statement_timestamp()) at time zone 'Europe/Vilnius')::date
    and (j.driver_id=d.driver_id or exists (
      select from public.journey_drivers c where c.journey_id=j.id and c.driver_id=d.driver_id))
  having count(*)=1
) chosen on true
where d.decision is distinct from 'reject';
revoke all on public.journey_toyota_active from public,anon,authenticated;

create or replace view public.journey_toyota_audits as
select row_no,event_date,plate,kind,comment,place,journey_id
from public.journey_toyota_active where journey_id is not null;

-- Retain the old validator internally, without allowing unreviewed register writes.
revoke all on function public.journey_import_toyota_audits(jsonb,boolean) from public,anon,authenticated;

create function public.journey_sync_toyota_audits(p_rows jsonb,p_apply boolean)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  revision_id uuid;
  plan jsonb;
  events_in jsonb;
begin
  if auth.uid() is null or ('car_transporter'=any(public.journey_report_modes())) is not true then
    raise exception 'journey_forbidden' using errcode='42501';
  end if;
  if p_apply is null then raise exception 'journey_invalid_import'; end if;
  if p_apply then perform pg_advisory_xact_lock(hashtextextended('journey_toyota_register',0)); end if;
  perform public.journey_import_toyota_audits(p_rows,false);
  if exists (select from jsonb_to_recordset(p_rows) r(row_no int,driver text)
    group by row_no having count(*)>1 or max(length(driver))>250) then
    raise exception 'journey_invalid_import';
  end if;
  select revision into revision_id from public.journey_toyota_audit_register where singleton;

  with accounts as materialized (
    select d.driver_id, public.journey_incident_driver_key(regexp_replace(btrim(d.driver_name),'_[0-9]+$','')) as name_key
    from public.journey_dossier_drivers() d where d.mode='car_transporter'
  ), unique_names as (
    select name_key,min(driver_id::text)::uuid driver_id from accounts
    where name_key ~ '^[^ ]{2,}( [^ ]{2,})+$' group by name_key having count(*)=1
  ), incoming as (
    select m.*,x.driver,x.review_action,x.review_driver,x.preview_result,x.review_version,
      public.journey_toyota_key(m.event_date,m.plate,m.kind,m.place,m.comment) as event_key
    from public.journey_match_toyota_audits(p_rows) m join jsonb_to_recordset(p_rows)
      x(row_no integer,driver text,review_action text,review_driver uuid,preview_result text,review_version uuid) using(row_no)
  ), previous as (
    select public.journey_toyota_key(e.event_date,e.plate,e.kind,e.place,e.comment) as event_key
    from public.journey_toyota_audit_register a cross join lateral jsonb_to_recordset(a.events)
      e(event_date date,plate text,kind text,place text,comment text)
  ), classified as (
    select i.*,u.driver_id as matched_id,valid.driver_id as selected_id,
      case
        when d.decision in ('assign','reject') and d.reported_driver is distinct from i.driver then 'review_change'
        when d.decision='reject' then 'rejected'
        when d.decision='assign' then 'duplicate'
        when i.match_count=1 then case when p.event_key is not null then 'duplicate' else 'ready' end
        when u.driver_id is not null then 'auto_driver'
        when d.decision='waiting' and d.reported_driver is not distinct from i.driver then 'waiting'
        when i.match_count>1 then 'multiple_trips'
        else 'audit_no_trip' end as result
    from incoming i
    left join previous p using(event_key)
    left join public.journey_toyota_reviews d using(event_key)
    left join accounts valid on valid.driver_id=i.review_driver
    left join unique_names u on i.driver !~ '[.,;/]' and
      public.journey_incident_driver_key(regexp_replace(btrim(i.driver),'_[0-9]+$',''))=u.name_key
  )
  select jsonb_agg(to_jsonb(c) order by row_no) into plan from classified c;

  if p_apply then
    if exists (select from jsonb_array_elements(plan) p
      where (p->>'review_version')::uuid is distinct from revision_id
        or p->>'preview_result' is distinct from p->>'result'
        or (p->>'review_action'='assign' and p->>'selected_id' is null)
    ) then raise exception 'journey_toyota_preview_changed'; end if;

    insert into public.journey_toyota_reviews(event_key,reported_driver,decision,driver_id,reviewed_by)
    select event_key,driver,
      case when result='auto_driver' then 'assign' when review_action in ('assign','reject') then review_action else 'waiting' end,
      case when result='auto_driver' then matched_id when review_action='assign' then selected_id end,auth.uid()
    from jsonb_to_recordset(plan) p(event_key bytea,driver text,result text,review_action text,matched_id uuid,selected_id uuid)
    where result in ('auto_driver','audit_no_trip','multiple_trips')
       or (result in ('waiting','review_change') and review_action in ('assign','reject'))
    on conflict(event_key) do update set reported_driver=excluded.reported_driver,decision=excluded.decision,
      driver_id=excluded.driver_id,reviewed_by=excluded.reviewed_by,reviewed_at=clock_timestamp();

    select jsonb_agg(to_jsonb(e) order by row_no) into events_in from jsonb_to_recordset(p_rows)
      e(row_no integer,event_date date,plate text,kind text,comment text,place text,driver text);
    insert into public.journey_toyota_audit_register(events) values(events_in)
    on conflict(singleton) do update set events=excluded.events,revision=gen_random_uuid();
  end if;
  return (select jsonb_agg(jsonb_build_object('source_row',row_no,'source_id',event_date||' · '||plate,
    'review_version',revision_id,'result',case
      when not p_apply then result
      when result='ready' then 'imported'
      when result='auto_driver' then 'assigned'
      when result in ('audit_no_trip','multiple_trips','waiting','review_change') then
        case when review_action='assign' then 'assigned' when review_action='reject' then 'rejected'
          when result='review_change' then 'review_change' else 'waiting' end
      else result end) order by row_no)
    from jsonb_to_recordset(plan) p(row_no integer,event_date text,plate text,result text,review_action text));
end;
$$;
revoke all on function public.journey_sync_toyota_audits(jsonb,boolean) from public,anon;
grant execute on function public.journey_sync_toyota_audits(jsonb,boolean) to authenticated;

-- Show account-only events before a trip exists. Use the same row after a trip appears.
do $$
declare
  dossier text := pg_get_functiondef('public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure);
  anchor constant text := 'into response from person';
begin
  if strpos(dossier,anchor)=0 then raise exception 'journey_toyota_dossier_source_not_found'; end if;
  execute replace(dossier,anchor,$query$|| jsonb_build_object('toyota_entries', coalesce((
      select jsonb_agg(jsonb_build_object('occurred_on',a.event_date,'plate',a.plate,'kind',a.kind,
        'place',a.place,'comment',a.comment) order by a.event_date desc,a.row_no)
      from public.journey_toyota_active a
      where 'car_transporter'=any(modes) and a.event_date between year_start and last_day
        and ((a.driver_id::text=person.driver_key and (not own_report or a.driver_id=auth.uid()))
          or (a.driver_id is null and exists (select from driver_assignments x where x.journey_id=a.journey_id)))
    ),'[]'::jsonb))
    $query$ || anchor);
end;
$$;

notify pgrst,'reload schema';
commit;
