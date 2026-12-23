begin;

-- Source identity survives row reordering. Only a complete snapshot can mark an I absent.
create table public.journey_defect_register (
  source_id text primary key,
  occurred_on date not null,
  truck_number text,
  reported_driver text,
  claim_status text check (claim_status in ('I','G/A','G')),
  details jsonb not null,
  state text not null check (state in ('pending','assigned','rejected','linked')),
  driver_id uuid references public.profiles(id),
  driver_name text,
  mode text,
  scope_modes text[] not null,
  updated_by uuid not null,
  updated_at timestamptz not null default clock_timestamp(),
  missing_since timestamptz,
  check ((state = 'assigned') = (driver_id is not null)),
  check (state <> 'assigned' or (mode is not null and driver_name is not null))
);
alter table public.journey_defect_register enable row level security;
revoke all on public.journey_defect_register from public, anon, authenticated;
create index journey_defect_driver on public.journey_defect_register(driver_id, occurred_on) where state = 'assigned';
create index if not exists journey_defect_external_id on public.journey_imported_incidents(upper(source_id))
  where source = 'legal_defects';

create function public.journey_sync_defects(p_rows jsonb, p_apply boolean, p_from date, p_to date, p_full boolean)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  modes text[] := public.journey_report_modes();
  plan_rows jsonb;
  linked_rows jsonb;
  outcome jsonb;
begin
  if coalesce(cardinality(modes), 0) = 0 or auth.uid() is null then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if p_apply is null or p_full is null or jsonb_typeof(p_rows) is distinct from 'array'
    or jsonb_array_length(p_rows) not between 1 and 5000 or p_from > p_to
    or (p_full and (p_from is null or p_to is null))
    or exists (
      select from jsonb_to_recordset(p_rows) x(row_no int, external_id text, event_date date, plate text, claim_status text)
      where x.row_no is null or x.row_no < 2 or coalesce(length(trim(x.external_id)),0) not between 1 and 150
        or x.event_date is null or not isfinite(x.event_date) or x.event_date < p_from or x.event_date > p_to
        or x.plate !~ '^[A-Z0-9]{2,20}$' or x.claim_status not in ('I','G/A','G')
        or (p_full and x.claim_status is null)
    ) then raise exception 'journey_invalid_import'; end if;
  if p_apply then
    perform pg_advisory_xact_lock(hashtextextended('journey_incident_import:legal_defects', 0));
  end if;

  with input as materialized (
    select x.*, upper(trim(x.external_id)) as key,
      public.journey_incident_driver_key(x.driver) as name_key,
      coalesce(regexp_replace(x.driver,'[[:space:]]','','g') = '-=-=-=-',false) as expedition,
      row_number() over (partition by upper(trim(x.external_id))
        order by coalesce(regexp_replace(x.driver,'[[:space:]]','','g') = '-=-=-=-',false), x.row_no) as occurrence,
      jsonb_build_object('comment', left(trim(x.comment),1000),'indicator',left(trim(x.indicator),150),
        'loading_place',left(trim(x.loading_place),250),'unloading_place',left(trim(x.unloading_place),250)) as details
    from jsonb_to_recordset(p_rows) x(row_no int,external_id text,event_date date,plate text,driver text,
      claim_status text,comment text,indicator text,loading_place text,unloading_place text,
      review_action text,review_driver uuid,review_version timestamptz,preview_result text)
  ), accounts as materialized (
    select d.*, public.journey_incident_driver_key(d.driver_name) as name_key
    from public.journey_dossier_drivers() d
  ), unique_accounts as (
    select name_key, min(driver_id::text)::uuid as driver_id from accounts
    where name_key like '% %' group by name_key having count(*) = 1
  ), classified as (
    select i.*, s.updated_at as version, s.state as prior, s.driver_id as prior_driver,
      s.driver_name as prior_name, s.mode as prior_mode, u.driver_id as matched_driver,
      case when 'G' in (l.claim_status,s.claim_status) then 'G'
        when 'G/A' in (l.claim_status,s.claim_status) and i.claim_status = 'I' then 'G/A'
        else coalesce(i.claim_status,l.claim_status,s.claim_status) end as effective,
      case
        -- Keep the ID present for full-list reconciliation, but never assign or save this row.
        when i.expedition then 'expedition'
        when i.occurrence > 1 then 'duplicate'
        when s.mode is not null and not (s.mode = any(modes)) then 'duplicate'
        when l.journey_id is not null and public.journey_report_editable(j) is not true then 'duplicate'
        when l.source_id is not null and (l.occurred_on,l.truck_number) is distinct from (i.event_date,i.plate)
          then 'conflict'
        when l.journey_id is not null then 'linked'
        when s.state in ('assigned','rejected') and (s.occurred_on,s.truck_number,s.reported_driver)
          is not distinct from (i.event_date,i.plate,i.driver) then s.state
        when s.state in ('assigned','rejected','linked') then 'review_change'
        when matches.n = 1 and matches.same_driver = 1 then 'ready'
        when u.driver_id is not null then 'account'
        when matches.n > 1 then 'multiple_trips'
        when matches.n = 1 then 'driver_mismatch'
        else 'no_trip' end as route,
      (s.occurred_on,s.truck_number,s.reported_driver)
        is distinct from (i.event_date,i.plate,i.driver) as identity_changed,
      s.missing_since is not null or s.source_id is null or
        (s.occurred_on,s.truck_number,s.reported_driver,s.details)
        is distinct from (i.event_date,i.plate,i.driver,i.details) as changed,
      s.claim_status as prior_status, l.claim_status as linked_status
    from input i
    left join public.journey_defect_register s on s.source_id = i.key
    left join unique_accounts u on u.name_key = i.name_key
    left join lateral (
      select t.* from public.journey_imported_incidents t
      where t.source = 'legal_defects' and upper(t.source_id) = i.key
      order by (t.journey_id is not null) desc,t.source_id limit 1
    ) l on true
    left join public.journey_sheets j on j.id = l.journey_id
    left join lateral (
      select count(*) n, count(*) filter (where i.name_key like '% %' and i.name_key in (
        public.journey_incident_driver_key(t.driver_name),public.journey_incident_driver_key(t.co_driver_name))) same_driver
      from public.journey_sheets t where not i.expedition and t.truck_number = i.plate and t.ended_at is not null
        and i.event_date between (t.started_at at time zone 'Europe/Vilnius')::date and (t.ended_at at time zone 'Europe/Vilnius')::date
        and public.journey_report_editable(t) and l.journey_id is null
    ) matches on true
  ), decisions as (
    select c.*, case
      when route in ('duplicate','conflict','expedition') then route
      when route = 'ready' then 'ready'
      when route = 'account' then 'auto_driver'
      when route = 'linked' and linked_status is distinct from effective then 'refresh_details'
      when route in ('linked','assigned','rejected') then
        case when version is null then 'baseline'
          when changed or prior_status is distinct from effective or prior <> route then 'refresh_details'
          else 'duplicate' end
      when prior = 'pending' and not identity_changed then
        case when changed or prior_status is distinct from effective then 'refresh_details' else 'waiting' end
      else route end as result
    from classified c
  )
  select jsonb_agg(to_jsonb(d) order by row_no) into plan_rows from decisions d;

  if p_apply and exists (
    select from jsonb_array_elements(plan_rows) p
    where p->>'preview_result' is distinct from p->>'result'
      or p->>'review_version' is distinct from p->>'version'
  ) then raise exception 'journey_defect_preview_changed'; end if;

  if p_apply then
    select jsonb_agg(p || jsonb_build_object('claim_status',p->>'effective')) into linked_rows
    from jsonb_array_elements(plan_rows) p where p->>'result' = 'ready';
    if linked_rows is not null then
      outcome := public.journey_import_incidents('cargo_damage',linked_rows,true);
      if exists (select from jsonb_array_elements(outcome) t where t->>'result' <> 'imported') then
        raise exception 'journey_defect_preview_changed';
      end if;
    end if;

    -- Never move a previously linked defect to another person on a status change.
    update public.journey_imported_incidents l
    set claim_status = p->>'effective',
      comment = coalesce(p#>>'{details,comment}',l.comment),
      indicator = coalesce(p#>>'{details,indicator}',l.indicator),
      loading_place = coalesce(p#>>'{details,loading_place}',l.loading_place),
      unloading_place = coalesce(p#>>'{details,unloading_place}',l.unloading_place)
    from jsonb_array_elements(plan_rows) p
    where p->>'route' = 'linked' and p->>'result' in ('baseline','refresh_details')
      and l.source = 'legal_defects' and upper(l.source_id) = p->>'key' and l.journey_id is not null
      and exists (select from public.journey_sheets j where j.id = l.journey_id and public.journey_report_editable(j));

    with choices as (
      select p.*, case
        when route in ('ready','linked') then 'linked'
        when route in ('assigned','rejected') then route
        when route = 'account' or review_action = 'assign' then 'assigned'
        when review_action = 'reject' then 'rejected'
        else 'pending' end as new_state
      from jsonb_to_recordset(plan_rows) p(key text,event_date date,plate text,driver text,
        effective text,details jsonb,route text,result text,review_action text,review_driver uuid,
        matched_driver uuid,prior_driver uuid,prior_name text,prior_mode text)
      where result not in ('conflict','duplicate','expedition')
        and (result <> 'waiting' or review_action in ('assign','reject'))
        and (route <> 'review_change' or review_action in ('assign','reject'))
    )
    insert into public.journey_defect_register
      (source_id,occurred_on,truck_number,reported_driver,claim_status,details,state,
        driver_id,driver_name,mode,scope_modes,updated_by)
    select c.key,c.event_date,c.plate,c.driver,c.effective,c.details,c.new_state,
      case when c.route = 'assigned' then c.prior_driver else a.driver_id end,
      case when c.route = 'assigned' then c.prior_name else a.driver_name end,
      case when c.route = 'assigned' then c.prior_mode else a.mode end,modes,auth.uid()
    from choices c left join public.journey_dossier_drivers() a
      on c.new_state = 'assigned' and c.route <> 'assigned'
      and a.driver_id = case when c.route = 'account' then c.matched_driver else c.review_driver end
    on conflict (source_id) do update set
      occurred_on=excluded.occurred_on,truck_number=excluded.truck_number,reported_driver=excluded.reported_driver,
      claim_status=excluded.claim_status,details=excluded.details,state=excluded.state,
      driver_id=excluded.driver_id,driver_name=excluded.driver_name,mode=excluded.mode,scope_modes=excluded.scope_modes,updated_by=excluded.updated_by,
      updated_at=excluded.updated_at,missing_since=null;
  end if;

  with absent as materialized (
    select s.source_id from public.journey_defect_register s
    where p_full and s.claim_status = 'I' and s.missing_since is null and s.occurred_on between p_from and p_to
      and (case when s.mode is null then s.scope_modes <@ modes else s.mode = any(modes) end)
      and (s.state <> 'linked' or exists (
        select from public.journey_imported_incidents i join public.journey_sheets j on j.id=i.journey_id
        where i.source='legal_defects' and upper(i.source_id)=s.source_id and public.journey_report_editable(j)
      ))
      and not exists (select from jsonb_array_elements(plan_rows) p where p->>'key'=s.source_id)
  ), marked as (
    update public.journey_defect_register s set missing_since=statement_timestamp(),updated_at=clock_timestamp(),updated_by=auth.uid()
    from absent a where p_apply and s.source_id=a.source_id
  ), results as (
    select (p->>'row_no')::int as source_row,p->>'external_id' as source_id,p->>'version' as review_version,
      case when not p_apply then p->>'result'
        when p->>'result' = 'ready' then 'imported'
        when p->>'result' = 'auto_driver' then 'assigned'
        when p->>'result' = 'refresh_details' then 'details_updated'
        when p->>'result' in ('no_trip','multiple_trips','driver_mismatch','waiting','review_change') then
          case p->>'review_action' when 'assign' then 'assigned' when 'reject' then 'rejected'
            else case when p->>'route' = 'review_change' then 'review_change' else 'waiting' end end
        else p->>'result' end as result
    from jsonb_array_elements(plan_rows) p
    union all
    select null,source_id, null,case when p_apply then 'missing_i' else 'mark_i' end from absent
  )
  select jsonb_agg(to_jsonb(r) order by source_row,source_id) into outcome from results r;
  return outcome;
end;
$$;
revoke all on function public.journey_sync_defects(jsonb,boolean,date,date,boolean) from public,anon;
grant execute on function public.journey_sync_defects(jsonb,boolean,date,date,boolean) to authenticated;

-- Historical trip totals remain intact. Hide absent preliminary claims in active driver statistics.
create view public.journey_current_incidents as
select h.* from public.journey_incident_history h
where not exists (
  select from public.journey_defect_register s
  where h.kind = 'cargo_damage' and s.source_id = upper(h.source_id)
    and s.state = 'linked' and s.missing_since is not null
);

create view public.journey_direct_incidents as
select source_id, occurred_on, indicator, comment, driver_id, driver_name, mode,decision,
  'traffic_accident'::text as kind,null::text as claim_status,null::text as loading_place,null::text as unloading_place
from public.journey_accident_reviews
union all
select source_id, occurred_on, details->>'indicator',details->>'comment',driver_id,driver_name,mode,'assign',
  'cargo_damage',claim_status,details->>'loading_place',details->>'unloading_place'
from public.journey_defect_register
where state='assigned' and missing_since is null;
revoke all on public.journey_current_incidents, public.journey_direct_incidents from public,anon,authenticated;

do $$
declare
  dossier text := pg_get_functiondef('public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure);
  warnings text := pg_get_functiondef('public.journey_annual_driver_warnings(integer[])'::regprocedure);
begin
  if strpos(dossier,'public.journey_accident_reviews r')=0
    or strpos(dossier,'''kind'', ''traffic_accident'', ''occurred_on''')=0
    or strpos(warnings,'r.driver_name, 1, 0')=0 then
    raise exception 'apply_20261223000000_journey_accident_reviews_first';
  end if;
  dossier := replace(dossier,'public.journey_accident_reviews r','public.journey_direct_incidents r');
  dossier := replace(dossier,'public.journey_incident_history','public.journey_current_incidents');
  execute replace(dossier,'''kind'', ''traffic_accident'', ''occurred_on''',
    $fields$'kind', r.kind, 'claim_status',r.claim_status,
          'loading_place', case when not own_report then r.loading_place end,
          'unloading_place', case when not own_report then r.unloading_place end, 'occurred_on'$fields$);
  warnings := replace(warnings,'public.journey_accident_reviews r','public.journey_direct_incidents r');
  warnings := replace(warnings,'public.journey_incident_history','public.journey_current_incidents');
  execute replace(warnings,'r.driver_name, 1, 0',
    $fields$r.driver_name, (r.kind='traffic_accident')::int, (r.kind='cargo_damage')::int$fields$);
end;
$$;

notify pgrst,'reload schema';
commit;
