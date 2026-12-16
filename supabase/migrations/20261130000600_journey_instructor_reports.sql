begin;

create function public.journey_report_modes()
returns text[] language sql stable security definer set search_path = ''
as $$
  select coalesce((
    select case p.role::text
      when 'admin' then array['car_transporter', 'truck']
      when 'instructor' then array['car_transporter']
      when 'truck_instructor' then array['truck']
    end
    from public.profiles p where p.id = auth.uid() and p.is_active is distinct from false
  ), '{}'::text[])
$$;

create function public.journey_report_editable(public.journey_sheets)
returns boolean language sql stable security definer set search_path = ''
as $$
  select public.journey_approval_mode($1) = any (public.journey_report_modes())
$$;

create function public.journey_check_report_fleet(p_mode text, p_brand text)
returns void language plpgsql stable set search_path = ''
as $$
begin
  if p_mode is null or p_brand is null or not (p_mode = any (public.journey_report_modes()))
    or not (
      (p_mode = 'truck' and p_brand in ('mercedes_benz', 'man'))
      or (p_mode = 'car_transporter' and p_brand in ('mercedes_benz', 'scania', 'volvo', 'renault'))
    ) then raise exception 'journey_invalid_fleet'; end if;
end;
$$;

revoke all on function public.journey_report_modes(), public.journey_report_editable(public.journey_sheets),
  public.journey_check_report_fleet(text, text)
  from public, anon, authenticated;
grant execute on function public.journey_report_editable(public.journey_sheets) to authenticated;

create or replace function public.journey_report_rows(p_kind text, p_closed_from date, p_closed_to date)
returns table (journey jsonb, fuel_purchased numeric, cutoff_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $$
declare
  modes text[] := public.journey_report_modes();
  v_from timestamptz;
  v_until timestamptz;
begin
  if cardinality(modes) = 0 then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if p_kind is null or p_kind not in ('completed', 'interim') then
    raise exception 'journey_invalid_report';
  end if;
  if p_kind = 'completed' then
    if not isfinite(p_closed_from) or not isfinite(p_closed_to) or p_closed_from > p_closed_to then
      raise exception 'journey_invalid_report_dates';
    end if;
    v_from := p_closed_from::timestamp at time zone 'Europe/Vilnius';
    v_until := (p_closed_to + 1)::timestamp at time zone 'Europe/Vilnius';
  end if;

  return query
    select to_jsonb(j), coalesce(f.total, 0), snapshot.cutoff
    from public.journey_sheets j
    cross join lateral (
      select coalesce(j.ended_at, (j.report_progress->>'measured_at')::timestamptz, statement_timestamp()) as cutoff
    ) snapshot
    cross join lateral (
      select sum(e.quantity_liters) as total
      from public.journey_expenses e
      where e.journey_id = j.id and e.expense_type = 'fuel' and e.recorded_at <= snapshot.cutoff
    ) f
    where public.journey_approval_mode(j) = any (modes)
      and (
      (p_kind = 'completed' and j.ended_at is not null
        and (v_from is null or j.ended_at >= v_from)
        and (v_until is null or j.ended_at < v_until))
      or (p_kind = 'interim' and j.ended_at is null)
    )
    order by case when p_kind = 'completed' then j.ended_at else j.started_at end desc, j.id desc;
end;
$$;

create or replace function public.journey_admin_update(p_id uuid, p_expected jsonb, p_changes jsonb)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  edited public.journey_sheets;
  local_time timestamp;
  current_truck text;
begin
  if cardinality(public.journey_report_modes()) = 0 then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if jsonb_typeof(p_changes) is distinct from 'object'
    or p_changes - array[
      'truck_number', 'driver_name', 'co_driver_name', 'transport_mode', 'truck_brand',
      'started_at', 'ended_at', 'start_odometer', 'end_odometer', 'start_fuel', 'end_fuel',
      'start_left_reading', 'start_right_reading', 'end_left_reading', 'end_right_reading',
      'report_board_l100', 'report_eco_score'
    ] <> '{}'::jsonb then
    raise exception 'journey_invalid_edit';
  end if;

  select target.truck_number into current_truck from public.journey_sheets target
  where target.id = p_id and public.journey_report_editable(target);
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('journey:' || current_truck, 0));
  select * into j from public.journey_sheets where id = p_id for update;
  if not found or not public.journey_report_editable(j) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if j.truck_number is distinct from current_truck
    or p_expected is null or not (to_jsonb(j) @> p_expected) then
    raise exception 'journey_edit_conflict';
  end if;

  edited := jsonb_populate_record(j, p_changes - 'started_at' - 'ended_at');
  if not public.journey_report_editable(edited) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  edited.truck_number := upper(regexp_replace(edited.truck_number, '[[:space:]-]', '', 'g'));
  edited.driver_name := nullif(btrim(edited.driver_name), '');
  edited.co_driver_name := nullif(btrim(edited.co_driver_name), '');
  if edited.truck_number is null or edited.truck_number !~ '^[A-Z0-9]{2,20}$'
    or edited.driver_name is null or char_length(edited.driver_name) > 120 then
    raise exception 'journey_invalid_edit';
  end if;

  -- Only the date and time of an existing boundary may be corrected.
  if p_changes ? 'started_at' then
    local_time := (p_changes->>'started_at')::timestamp;
    edited.started_at := local_time at time zone 'Europe/Vilnius';
    if local_time is null or not isfinite(local_time)
      or (edited.started_at at time zone 'Europe/Vilnius') <> local_time then
      raise exception 'journey_invalid_edit';
    end if;
  end if;
  if j.ended_at is not null and p_changes ? 'ended_at' then
    local_time := (p_changes->>'ended_at')::timestamp;
    edited.ended_at := local_time at time zone 'Europe/Vilnius';
    if local_time is null or not isfinite(local_time)
      or (edited.ended_at at time zone 'Europe/Vilnius') <> local_time then
      raise exception 'journey_invalid_edit';
    end if;
  end if;
  if edited.ended_at < edited.started_at then
    raise exception 'journey_invalid_edit';
  end if;
  if (edited.started_at is distinct from j.started_at and exists (
    select from public.journey_sheets where id = j.previous_journey_id and ended_at > edited.started_at
  )) or (edited.ended_at is distinct from j.ended_at and exists (
    select from public.journey_sheets where previous_journey_id = j.id and started_at < edited.ended_at
  )) then
    raise exception 'journey_linked_dates';
  end if;

  if edited.truck_number is distinct from j.truck_number and (
    j.previous_journey_id is not null
    or exists (select from public.journey_sheets where previous_journey_id = j.id)
  ) then
    raise exception 'journey_linked_truck';
  end if;

  if edited.truck_brand is not null or edited.transport_mode is not null
    or num_nonnulls(edited.start_left_reading, edited.start_right_reading, edited.end_left_reading, edited.end_right_reading) > 0 then
    perform public.journey_check_report_fleet(edited.transport_mode, edited.truck_brand);
  end if;
  if num_nonnulls(edited.start_left_reading, edited.start_right_reading) > 0 then
    edited.start_left_liters := public.journey_tank_liters(edited.transport_mode, edited.truck_brand, 'left', edited.start_left_reading);
    edited.start_right_liters := public.journey_tank_liters(edited.transport_mode, edited.truck_brand, 'right', edited.start_right_reading);
    edited.start_fuel := edited.start_left_liters + edited.start_right_liters;
  elsif j.start_left_reading is not null then
    raise exception 'journey_invalid_fuel';
  end if;
  if j.ended_at is not null and num_nonnulls(edited.end_left_reading, edited.end_right_reading) > 0 then
    edited.end_left_liters := public.journey_tank_liters(edited.transport_mode, edited.truck_brand, 'left', edited.end_left_reading);
    edited.end_right_liters := public.journey_tank_liters(edited.transport_mode, edited.truck_brand, 'right', edited.end_right_reading);
    edited.end_fuel := edited.end_left_liters + edited.end_right_liters;
  elsif j.end_left_reading is not null then
    raise exception 'journey_invalid_fuel';
  end if;

  update public.journey_sheets set
    truck_number = edited.truck_number,
    driver_name = edited.driver_name,
    co_driver_name = edited.co_driver_name,
    transport_mode = edited.transport_mode,
    truck_brand = edited.truck_brand,
    started_at = edited.started_at,
    ended_at = edited.ended_at,
    start_odometer = edited.start_odometer,
    end_odometer = case when j.ended_at is not null then edited.end_odometer end,
    start_fuel = edited.start_fuel,
    end_fuel = case when j.ended_at is not null then edited.end_fuel end,
    start_left_reading = edited.start_left_reading,
    start_right_reading = edited.start_right_reading,
    start_left_liters = case when edited.start_left_reading is not null then edited.start_left_liters end,
    start_right_liters = case when edited.start_right_reading is not null then edited.start_right_liters end,
    end_left_reading = case when j.ended_at is not null then edited.end_left_reading end,
    end_right_reading = case when j.ended_at is not null then edited.end_right_reading end,
    end_left_liters = case when j.ended_at is not null and edited.end_left_reading is not null then edited.end_left_liters end,
    end_right_liters = case when j.ended_at is not null and edited.end_right_reading is not null then edited.end_right_liters end,
    report_board_l100 = case when j.ended_at is not null then edited.report_board_l100 end,
    report_eco_score = case when j.ended_at is not null then edited.report_eco_score end
  where id = j.id returning * into j;
  return j;
end;
$$;

create or replace function public.journey_admin_update(p_id uuid, p_expected jsonb, p_changes jsonb, p_progress jsonb)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  progress jsonb;
  local_time timestamp;
  measured_at timestamptz;
  v_mode text;
  v_brand text;
  odometer integer;
  left_reading numeric;
  right_reading numeric;
  left_liters numeric;
  right_liters numeric;
  board_l100 numeric;
  eco_score numeric;
begin
  j := public.journey_admin_update(p_id, p_expected, p_changes);
  if j.ended_at is not null or jsonb_typeof(j.report_progress) is distinct from 'object'
    or jsonb_typeof(p_progress) is distinct from 'object'
    or p_progress - array['measured_at', 'odometer', 'left_reading', 'right_reading', 'board_l100', 'eco_score'] <> '{}'::jsonb
    or not (p_expected ? 'report_progress') then
    raise exception 'journey_invalid_progress';
  end if;

  progress := j.report_progress || p_progress;
  measured_at := (j.report_progress->>'measured_at')::timestamptz;
  if p_progress ? 'measured_at' then
    local_time := (p_progress->>'measured_at')::timestamp;
    measured_at := local_time at time zone 'Europe/Vilnius';
    if local_time is null or not isfinite(local_time)
      or (measured_at at time zone 'Europe/Vilnius') <> local_time then
      raise exception 'journey_invalid_progress';
    end if;
  end if;
  odometer := (progress->>'odometer')::integer;
  left_reading := (progress->>'left_reading')::numeric;
  right_reading := (progress->>'right_reading')::numeric;
  board_l100 := (progress->>'board_l100')::numeric;
  eco_score := (progress->>'eco_score')::numeric;
  v_mode := coalesce(j.transport_mode, progress->>'transport_mode');
  v_brand := coalesce(j.truck_brand, progress->>'truck_brand');
  if measured_at is null or measured_at < j.started_at or odometer is null or odometer < j.start_odometer
    or left_reading is null or right_reading is null
    or (board_l100 is not null and not (board_l100 between 0 and 99999.99))
    or (eco_score is not null and not (eco_score between 0 and 99999.99)) then
    raise exception 'journey_invalid_progress';
  end if;
  perform public.journey_check_report_fleet(v_mode, v_brand);
  left_liters := public.journey_tank_liters(v_mode, v_brand, 'left', left_reading);
  right_liters := public.journey_tank_liters(v_mode, v_brand, 'right', right_reading);

  update public.journey_sheets
  set report_progress = progress || jsonb_build_object(
    'measured_at', measured_at, 'odometer', odometer, 'left_reading', left_reading, 'right_reading', right_reading,
    'fuel', left_liters + right_liters, 'left_liters', left_liters, 'right_liters', right_liters,
    'transport_mode', v_mode, 'truck_brand', v_brand, 'board_l100', round(board_l100, 2), 'eco_score', round(eco_score, 2)
  )
  where id = p_id returning * into j;
  return j;
end;
$$;

create or replace function public.journey_admin_update_expense(
  p_id uuid, p_expected jsonb, p_changes jsonb, p_reset_decision boolean
)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  e public.journey_expenses;
  edited public.journey_expenses;
  local_time timestamp;
  reset_decision boolean;
begin
  if cardinality(public.journey_report_modes()) = 0 then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if jsonb_typeof(p_changes) is distinct from 'object'
    or p_changes - array[
      'expense_type', 'description', 'payment_method', 'quantity_liters', 'amount', 'currency', 'country', 'recorded_at'
    ] <> '{}'::jsonb then
    raise exception 'journey_invalid_edit';
  end if;

  select entry.* into e from public.journey_expenses entry
  join public.journey_sheets j on j.id = entry.journey_id
  where entry.id = p_id and public.journey_report_editable(j)
  for share of j for update of entry;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if jsonb_typeof(p_expected) is distinct from 'object'
    or not (to_jsonb(e) @> (p_expected - 'recorded_at' - 'approved_at'))
    or e.recorded_at is distinct from (p_expected->>'recorded_at')::timestamptz
    or e.approved_at is distinct from (p_expected->>'approved_at')::timestamptz then
    raise exception 'journey_edit_conflict';
  end if;

  edited := jsonb_populate_record(e, p_changes - 'recorded_at');
  if p_changes ? 'recorded_at' then
    local_time := (p_changes->>'recorded_at')::timestamp;
    edited.recorded_at := local_time at time zone 'Europe/Vilnius';
    if local_time is null or not isfinite(local_time)
      or (edited.recorded_at at time zone 'Europe/Vilnius') <> local_time then
      raise exception 'journey_invalid_edit';
    end if;
  end if;

  reset_decision := e.approved_at is not null
    and (edited.amount, edited.currency, edited.payment_method, edited.expense_type)
      is distinct from (e.amount, e.currency, e.payment_method, e.expense_type);
  if reset_decision and p_reset_decision is distinct from true then
    raise exception 'journey_expense_decision_reset_required';
  end if;

  update public.journey_expenses
  set expense_type = edited.expense_type, description = nullif(btrim(edited.description), ''),
      payment_method = edited.payment_method, quantity_liters = edited.quantity_liters,
      amount = edited.amount, currency = edited.currency, country = edited.country, recorded_at = edited.recorded_at,
      approved_at = case when not reset_decision then e.approved_at end,
      approved_by = case when not reset_decision then e.approved_by end,
      approved_by_name = case when not reset_decision then e.approved_by_name end,
      approval_decision = case when not reset_decision then e.approval_decision end,
      compensated_amount = case when not reset_decision then e.compensated_amount end
  where id = p_id;
  return e.journey_id;
end;
$$;

create or replace function public.journey_save_incident_counts(
  p_id uuid, p_fuel_theft_count integer, p_traffic_accident_count integer, p_cargo_defect_count integer,
  p_expected jsonb
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
begin
  if num_nonnulls(p_fuel_theft_count, p_traffic_accident_count, p_cargo_defect_count) <> 3
    or least(p_fuel_theft_count, p_traffic_accident_count, p_cargo_defect_count) < 0 then
    raise exception 'journey_invalid_incident_counts';
  end if;

  select target.* into j from public.journey_sheets target
  where target.id = p_id and (
    public.journey_report_editable(target)
    or (target.driver_id = auth.uid() and public.journey_driver_name() is not null)
  ) for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  if (j.fuel_theft_count, j.traffic_accident_count, j.cargo_defect_count)
    = (p_fuel_theft_count, p_traffic_accident_count, p_cargo_defect_count) then
    return;
  end if;
  if p_expected is distinct from jsonb_build_object(
    'fuel_theft_count', j.fuel_theft_count,
    'traffic_accident_count', j.traffic_accident_count,
    'cargo_defect_count', j.cargo_defect_count
  ) then
    raise exception 'journey_edit_conflict';
  end if;

  update public.journey_sheets
  set fuel_theft_count = p_fuel_theft_count,
      traffic_accident_count = p_traffic_accident_count,
      cargo_defect_count = p_cargo_defect_count
  where id = p_id;
end;
$$;

revoke all on function public.journey_report_rows(text, date, date),
  public.journey_admin_update(uuid, jsonb, jsonb),
  public.journey_admin_update(uuid, jsonb, jsonb, jsonb),
  public.journey_admin_update_expense(uuid, jsonb, jsonb, boolean),
  public.journey_save_incident_counts(uuid, integer, integer, integer, jsonb) from public, anon, authenticated;
grant execute on function public.journey_report_rows(text, date, date),
  public.journey_admin_update(uuid, jsonb, jsonb),
  public.journey_admin_update(uuid, jsonb, jsonb, jsonb),
  public.journey_admin_update_expense(uuid, jsonb, jsonb, boolean),
  public.journey_save_incident_counts(uuid, integer, integer, integer, jsonb) to authenticated;

notify pgrst, 'reload schema';
commit;
