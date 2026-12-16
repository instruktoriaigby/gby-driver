begin;

alter table public.journey_sheets add column if not exists trip_manager_id uuid references public.managers(id);
alter table public.journey_payroll_batches drop constraint if exists journey_payroll_batches_check;

create or replace function public.journey_start_with_manager(
  p_id uuid, p_truck text, p_co_driver text, p_previous_id uuid, p_odometer integer,
  p_mode text, p_brand text, p_left numeric, p_right numeric, p_start_date date, p_basis text,
  p_corrected_left numeric, p_corrected_right numeric, p_manager_id uuid
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare trip public.journey_sheets;
begin
  if p_mode is distinct from 'truck' or not exists (
    select from public.managers m where m.id = p_manager_id and m.transport_mode::text = 'truck'
      and m.is_active is distinct from false
  ) then raise exception 'journey_expense_manager_required'; end if;
  trip := public.journey_start_with_fuel_review(p_id, p_truck, p_co_driver, p_previous_id, p_odometer,
    p_mode, p_brand, p_left, p_right, p_start_date, p_basis, p_corrected_left, p_corrected_right);
  if trip.trip_manager_id is null and trip.ended_at is null then
    update public.journey_sheets j set trip_manager_id = p_manager_id where j.id = trip.id returning * into trip;
  end if;
  return trip;
end;
$$;

create or replace function public.journey_payroll_is_manager(b public.journey_payroll_batches)
returns boolean language sql stable security definer set search_path = ''
as $$
  select b.fleet = 'truck' and b.created_at >= now() - interval '30 days' and exists (
    select from public.journey_manager_approvers a join public.managers m on m.id::text = a.manager_id
    join public.profiles p on p.id = a.user_id
    where a.user_id = auth.uid() and m.transport_mode::text = 'truck'
      and m.is_active is distinct from false and p.is_active is distinct from false
  )
$$;

create or replace function public.journey_payroll_create(p_ids uuid[], p_fleet text, p_manager_id uuid)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare reports jsonb; new_id uuid;
begin
  if not coalesce(p_fleet = any (public.journey_report_modes()), false) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if coalesce(cardinality(p_ids), 0) not between 1 and 100 then raise exception 'payroll_selection'; end if;
  select jsonb_agg(to_jsonb(r) order by r.journey->>'ended_at' desc, r.journey->>'id')
    into reports from public.journey_accounting_rows(p_ids) r where r.journey->>'transport_mode' = p_fleet;
  if jsonb_array_length(reports) is distinct from cardinality(p_ids) then raise exception 'payroll_selection'; end if;
  insert into public.journey_payroll_batches (fleet, created_by, completed_at, reports)
  values (p_fleet, auth.uid(), case when p_fleet = 'car_transporter' then now() end, reports) returning id into new_id;
  return new_id;
end;
$$;

-- Only currently approved accident fines for the primary driver are available for deduction.
create or replace view public.journey_payroll_deductible_fines as
select e.journey_id, e.event_key, e.source_id, e.occurred_on, e.indicator, r.amount_eur, r.reviewed_at
from public.journey_traffic_accident_events e
join public.journey_accident_fine_reviews r using (journey_id, event_key)
join public.journey_sheets j on j.id = e.journey_id
where r.decision = 'approved'
  and r.driver_key = public.journey_incident_driver_key(regexp_replace(btrim(j.driver_name), '_[0-9]{4}$', ''));
revoke all on public.journey_payroll_deductible_fines from public, anon, authenticated;

create or replace function public.journey_payroll_read(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare batch public.journey_payroll_batches; office boolean; manager boolean;
begin
  select * into batch from public.journey_payroll_batches where id = p_id;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  office := public.journey_payroll_can_manage(batch) is true;
  manager := public.journey_payroll_is_manager(batch) is true;
  if not (office or manager) then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  return jsonb_build_object('fleet', batch.fleet, 'completed', batch.completed_at is not null,
    'office', office, 'can_fill', batch.completed_at is null and manager,
    'rows', (select jsonb_agg(jsonb_build_object(
      'id', r->'journey'->'id', 'driver', r->'journey'->'driver_name', 'truck', r->'journey'->'truck_number',
      'started', r->'journey'->'started_at', 'ended', r->'journey'->'ended_at', 'days', r->'work_days',
      'manager', m.full_name, 'filled', r ? 'payroll' or batch.completed_at is not null,
      'fines', case when manager and batch.completed_at is null and not (r ? 'payroll') then
        coalesce((select jsonb_agg(to_jsonb(f) - 'journey_id' order by f.occurred_on, f.event_key)
          from public.journey_payroll_deductible_fines f where f.journey_id = (r->'journey'->>'id')::uuid), '[]'::jsonb) end
      ) order by ord)
      from jsonb_array_elements(batch.reports) with ordinality as item(r, ord)
      left join public.managers m on m.id = (r->'journey'->>'trip_manager_id')::uuid),
    'mail', case when office then (
      select coalesce(jsonb_agg(jsonb_build_object('recipient', m.recipient,
        'status', case when m.sent_at is not null then 'sent' when m.failed_at is not null then 'failed' else 'queued' end)
        order by m.recipient), '[]'::jsonb) from public.journey_payroll_mail m where m.batch_id = p_id
    ) end);
end;
$$;

create or replace function public.journey_payroll_save_line(
  p_id uuid, p_journey_id uuid, p_rate numeric, p_adr numeric, p_bonus numeric, p_fines jsonb
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  batch public.journey_payroll_batches;
  trip public.journey_sheets;
  row_data jsonb;
  inspected_fines jsonb;
  fine_total numeric;
  saved_bonus numeric;
begin
  select * into batch from public.journey_payroll_batches where id = p_id for update;
  if not found or public.journey_payroll_is_manager(batch) is not true then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  select r into row_data from jsonb_array_elements(batch.reports) r where r->'journey'->>'id' = p_journey_id::text;
  if row_data is null or batch.completed_at is not null or row_data ? 'payroll' then raise exception 'payroll_line_filled'; end if;
  if exists (select from unnest(array[p_rate, p_adr, p_bonus]) v
    where v is null or v not between 0 and 99999999.99 or v <> round(v, 2))
    or jsonb_typeof(p_fines) is distinct from 'array' then raise exception 'payroll_values'; end if;
  if jsonb_array_length(p_fines) <> (select count(distinct value->'event_key') from jsonb_array_elements(p_fines))
  then raise exception 'payroll_values'; end if;
  select * into trip from public.journey_sheets j where j.id = p_journey_id and j.ended_at is not null
    and public.journey_approval_mode(j) = 'truck' for update;
  if not found or (trip.started_at, trip.ended_at, trip.driver_id, trip.driver_name, trip.truck_number) is distinct from (
    (row_data->'journey'->>'started_at')::timestamptz, (row_data->'journey'->>'ended_at')::timestamptz,
    (row_data->'journey'->>'driver_id')::uuid, row_data->'journey'->>'driver_name', row_data->'journey'->>'truck_number'
  ) then raise exception 'payroll_trip_changed'; end if;
  select b.manager_bonus into saved_bonus from public.journey_bonuses b where b.journey_id = trip.id;
  if coalesce(saved_bonus, 0) is distinct from coalesce((row_data->'bonuses'->>'manager_bonus')::numeric, 0)
  then raise exception 'payroll_trip_changed'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('event_key', f.event_key, 'reviewed_at', f.reviewed_at)), '[]'::jsonb),
    coalesce(sum(f.amount_eur) filter (where v.deduct is true), 0)
    into inspected_fines, fine_total
  from public.journey_payroll_deductible_fines f
  left join jsonb_to_recordset(p_fines) v(event_key jsonb, reviewed_at timestamptz, deduct boolean)
    on v.event_key = f.event_key and v.reviewed_at = f.reviewed_at and v.deduct is not null
  where f.journey_id = trip.id;
  if jsonb_array_length(p_fines) <> jsonb_array_length(inspected_fines)
    or not (p_fines @> inspected_fines)
    or exists (select from jsonb_to_recordset(p_fines) v(deduct boolean) where deduct is null)
  then raise exception 'payroll_fines_changed'; end if;

  insert into public.journey_bonuses (journey_id, manager_bonus) values (trip.id, p_bonus)
  on conflict (journey_id) do update set manager_bonus = excluded.manager_bonus;
  select jsonb_agg(case when r->'journey'->>'id' = trip.id::text then
    jsonb_set(r, '{bonuses}', coalesce(nullif(r->'bonuses','null'), '{}'::jsonb)
      || jsonb_build_object('manager_bonus', p_bonus))
      || jsonb_build_object('payroll', jsonb_build_object('daily_rate', p_rate, 'adr_bonus', p_adr,
        'fine_deduction', fine_total, 'fine_decisions', p_fines, 'filled_by', auth.uid()))
    else r end order by ord) into batch.reports
  from jsonb_array_elements(batch.reports) with ordinality as item(r, ord);
  update public.journey_payroll_batches set reports = batch.reports,
    completed_at = case when not exists (select from jsonb_array_elements(batch.reports) r where not (r ? 'payroll')) then now() end
  where id = p_id;
end;
$$;

create or replace function public.journey_payroll_confirm_send(p_id uuid, p_recipients text[])
returns void language plpgsql security definer set search_path = ''
as $$
declare batch public.journey_payroll_batches;
begin
  select * into batch from public.journey_payroll_batches where id = p_id for update;
  if not found or public.journey_payroll_can_manage(batch) is not true then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if batch.fleet = 'truck' then
    if batch.completed_at is null or exists (select from jsonb_array_elements(batch.reports) r where not (r ? 'payroll'))
    then raise exception 'payroll_incomplete'; end if;
    -- Lock in the same order used by independent review edits.
    perform from public.journey_sheets j where j.id in (
      select (r->'journey'->>'id')::uuid from jsonb_array_elements(batch.reports) r
    ) order by j.id for share;
    if exists (
      select from jsonb_array_elements(batch.reports) r
      cross join lateral (
        select coalesce(jsonb_agg(jsonb_build_object('event_key', f.event_key, 'reviewed_at', f.reviewed_at)), '[]'::jsonb) keys
        from public.journey_payroll_deductible_fines f where f.journey_id = (r->'journey'->>'id')::uuid
      ) current_fines
      where jsonb_array_length(r->'payroll'->'fine_decisions') <> jsonb_array_length(current_fines.keys)
        or not (r->'payroll'->'fine_decisions' @> current_fines.keys)
    ) then raise exception 'payroll_fines_changed'; end if;
  end if;
  perform public.journey_payroll_queue(p_id, p_recipients);
end;
$$;

create or replace function public.journey_payroll_ready_count()
returns integer language sql stable security definer set search_path = ''
as $$
  select count(*)::integer from public.journey_payroll_batches b
  where b.fleet = 'truck' and b.completed_at is not null and public.journey_payroll_can_manage(b)
    and not exists (select from public.journey_payroll_mail m where m.batch_id = b.id and m.failed_at is null)
$$;

create or replace function public.journey_payroll_ready_ids()
returns setof uuid language sql stable security definer set search_path = ''
as $$
  select b.id from public.journey_payroll_batches b
  where b.fleet = 'truck' and b.completed_at is not null and public.journey_payroll_can_manage(b)
    and not exists (select from public.journey_payroll_mail m where m.batch_id = b.id and m.failed_at is null)
  order by b.created_at desc limit 50
$$;

create or replace function public.journey_pending_review_counts()
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'expenses', (select count(*) from public.journey_pending_expenses()),
    'startDates', (select count(*) from public.journey_pending_start_dates()),
    'payrollReady', public.journey_payroll_ready_count(),
    'accidentFines', (select count(*) from public.journey_traffic_accident_events e
      join public.journey_sheets j on j.id = e.journey_id
      where public.journey_report_editable(j) and not exists (
        select from public.journey_accident_fine_reviews r where r.journey_id = e.journey_id and r.event_key = e.event_key))
  )
$$;

create or replace function public.journey_bonus_summary(public.journey_sheets)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select case when public.journey_assigned_to_me(($1).id) or public.journey_can_review_trip(($1).id)
    or public.journey_report_editable($1) then
    (select jsonb_build_object('eco_daily', b.eco_daily, 'distance_bonus', b.distance_bonus, 'manager_bonus', b.manager_bonus)
       || case when public.journey_report_editable($1) then jsonb_build_object('incentive_bonus', b.incentive_bonus)
          else '{}'::jsonb end
     from public.journey_bonuses b where b.journey_id = ($1).id)
  end
$$;

create or replace function public.journey_claim_review_report(
  p_from date, p_to date, p_status text, p_driver text, p_truck text, p_journey_id uuid,
  p_fine_decision text, p_reason text
)
returns table (claim_date date, driver_name text, truck_number text, report_status text, reason text,
  amount_eur numeric, review jsonb)
language sql stable security definer set search_path = ''
as $$
  select c.* from public.journey_claim_review_report(p_from, p_to, p_status, p_driver, p_truck, p_journey_id) c
  where (p_fine_decision is null or (c.review is not null and coalesce(c.review->>'decision','pending') = p_fine_decision))
    and (nullif(btrim(p_reason), '') is null or strpos(lower(concat_ws(' ', c.reason,
      c.review->>'source_id', c.review->>'indicator', c.review->>'comment',
      case when c.review is not null then 'Eismo įvykis' end)), lower(btrim(p_reason))) > 0)
$$;

-- Keep payroll rates out of all ordinary accounting exports.
do $$
declare
  definition text := pg_get_functiondef('public.journey_accounting_rows(uuid[])'::regprocedure);
  history text := pg_get_functiondef('public.journey_history_column_matches(public.journey_sheets,text,text,jsonb)'::regprocedure);
  original constant text := 'to_jsonb(b) - ''journey_id''';
  revised constant text := 'to_jsonb(b) - array[''journey_id'', ''daily_salary_rate'']';
  eco_anchor constant text := 'if metric is null and j.report_eco_score between 0 and 100';
begin
  if strpos(definition, revised) = 0 then
    if strpos(definition, original) = 0 then raise exception 'journey_accounting_bonus_source_changed'; end if;
    execute replace(definition, original, revised);
  end if;
  if strpos(history, eco_anchor) = 0 then raise exception 'journey_history_eco_source_changed'; end if;
  execute replace(replace(history, eco_anchor,
    $sql$if j.transport_mode = 'truck' and j.report_eco_score >= 0 and j.report_eco_score < 60 then
          metric := -3;
        elsif metric is null and j.report_eco_score between 0 and 100$sql$),
    'when j.report_eco_score < 60 then -3', 'when j.report_eco_score < 60 then 0');
end;
$$;

revoke all on function public.journey_payroll_submit(uuid,jsonb), public.journey_payroll_queue(uuid,text[]) from authenticated;
revoke all on function public.journey_start_with_manager(uuid,text,text,uuid,integer,text,text,numeric,numeric,date,text,numeric,numeric,uuid),
  public.journey_payroll_save_line(uuid,uuid,numeric,numeric,numeric,jsonb),
  public.journey_payroll_confirm_send(uuid,text[]), public.journey_payroll_ready_count(), public.journey_payroll_ready_ids(),
  public.journey_claim_review_report(date,date,text,text,text,uuid,text,text) from public, anon, authenticated;
grant execute on function public.journey_start_with_manager(uuid,text,text,uuid,integer,text,text,numeric,numeric,date,text,numeric,numeric,uuid),
  public.journey_payroll_save_line(uuid,uuid,numeric,numeric,numeric,jsonb),
  public.journey_payroll_confirm_send(uuid,text[]), public.journey_payroll_ready_count(), public.journey_payroll_ready_ids(),
  public.journey_claim_review_report(date,date,text,text,text,uuid,text,text) to authenticated;

notify pgrst, 'reload schema';
commit;
