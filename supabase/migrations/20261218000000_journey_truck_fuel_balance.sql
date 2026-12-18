begin;

-- Truck callers pass a total in liters as the left argument with a null right argument.
-- Two readings keep the existing fleet-specific tank conversion.

create or replace function public.journey_validate_fuel_balance(p_total numeric)
returns numeric language plpgsql immutable set search_path = ''
as $$
begin
  if p_total is null or p_total not between 0 and 9999999.999 or p_total <> round(p_total, 3) then
    raise exception 'journey_invalid_fuel';
  end if;
  return p_total;
end;
$$;

revoke all on function public.journey_validate_fuel_balance(numeric) from public, anon, authenticated;

create or replace function public.journey_read_calculated_handover(p_truck text, p_mode text, p_managed boolean)
returns table (
  previous_journey_id uuid, start_odometer integer, transport_mode text, truck_brand text,
  start_left_reading numeric, start_right_reading numeric, previous_end_date date, calculated_fuel numeric
)
language sql stable security definer set search_path = ''
as $$
  select h.*, case when p_mode = 'truck' or j.end_left_reading is null then j.end_fuel end
  from (
    select x.* from public.journey_report_handover(p_truck, p_mode) x where p_managed
    union all
    select x.* from public.journey_read_start_context(p_truck) x where not p_managed
  ) h left join public.journey_sheets j on j.id = h.previous_journey_id
$$;

create or replace function public.journey_start_v2(
  p_id uuid, p_truck text, p_co_driver text, p_previous_id uuid, p_odometer integer,
  p_mode text, p_brand text, p_left numeric, p_right numeric
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  v_previous public.journey_sheets;
  v_journey public.journey_sheets;
  v_left numeric;
  v_right numeric;
  v_total numeric;
begin
  perform public.journey_check_fleet(p_mode, p_brand);
  -- The original write handles authorization, retries and serializes starts for the truck.
  -- The aggregate is filled below in the same transaction as the per-tank readings.
  v_journey := public.journey_start(p_id, p_truck, p_co_driver, p_previous_id, p_odometer, 0);
  if v_journey.truck_brand is not null then return v_journey; end if;
  select * into v_previous from public.journey_sheets where id = v_journey.previous_journey_id;
  if p_mode = 'truck' and p_right is null then
    if v_previous.transport_mode = p_mode and v_previous.truck_brand = p_brand then
      v_total := v_previous.end_fuel;
    end if;
    v_total := coalesce(v_total, public.journey_validate_fuel_balance(p_left));
    p_left := null;
  elsif v_previous.transport_mode = p_mode and v_previous.truck_brand = p_brand
    and v_previous.end_left_reading is not null and v_previous.end_right_reading is not null then
    p_left := v_previous.end_left_reading;
    p_right := v_previous.end_right_reading;
    v_left := v_previous.end_left_liters;
    v_right := v_previous.end_right_liters;
  elsif v_previous.transport_mode = p_mode and v_previous.truck_brand = p_brand
    and v_previous.end_fuel is not null then
    p_left := null;
    p_right := null;
    v_total := v_previous.end_fuel;
  else
    v_left := public.journey_tank_liters(p_mode, p_brand, 'left', p_left);
    v_right := public.journey_tank_liters(p_mode, p_brand, 'right', p_right);
  end if;
  update public.journey_sheets
    set transport_mode = p_mode, truck_brand = p_brand,
      start_left_reading = p_left, start_right_reading = p_right,
      start_left_liters = v_left, start_right_liters = v_right, start_fuel = coalesce(v_total, v_left + v_right)
    where id = v_journey.id returning * into v_journey;
  return v_journey;
end;
$$;

create or replace function public.journey_create_report(
  p_id uuid, p_truck text, p_previous_id uuid, p_odometer integer, p_mode text, p_brand text,
  p_left numeric, p_right numeric, p_start_date date, p_driver_ids uuid[]
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  previous public.journey_sheets;
  handover record;
  crew jsonb;
  driver_name text;
  left_liters numeric;
  right_liters numeric;
  total_liters numeric;
  start_time timestamptz;
begin
  if p_mode is null or not (p_mode = any (public.journey_report_modes())) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  perform public.journey_check_report_fleet(p_mode, p_brand);
  perform pg_advisory_xact_lock(hashtextextended('journey:' || p_truck, 0));
  select * into j from public.journey_sheets where id = p_id;
  if found then
    if not public.journey_report_editable(j) then raise exception 'journey_forbidden' using errcode = '42501'; end if;
    return j;
  end if;

  select * into handover from public.journey_report_handover(p_truck, p_mode);
  if handover.previous_journey_id is distinct from p_previous_id then raise exception 'journey_handover_changed'; end if;
  if p_start_date is null or not isfinite(p_start_date) or p_start_date < handover.previous_end_date then
    raise exception 'journey_start_handover_date';
  end if;
  select jsonb_object_agg(d.driver_id, d.driver_name) into crew
  from public.journey_assignable_drivers(p_mode) d where d.driver_id = any (p_driver_ids);
  if coalesce(cardinality(p_driver_ids), 0) not between 1 and 2 or crew is null
    or cardinality(p_driver_ids) <> (select count(*) from jsonb_object_keys(crew)) then
    raise exception 'journey_invalid_crew';
  end if;
  driver_name := crew->>(p_driver_ids[1]::text);

  select * into previous from public.journey_sheets where id = p_previous_id for share;
  start_time := case when p_start_date = handover.previous_end_date then previous.ended_at
    else p_start_date::timestamp at time zone 'Europe/Vilnius' end;
  if p_mode = 'truck' and p_right is null then
    if previous.transport_mode = p_mode and previous.truck_brand = p_brand then
      total_liters := previous.end_fuel;
    end if;
    total_liters := coalesce(total_liters, public.journey_validate_fuel_balance(p_left));
    p_left := null;
  else
    if previous.transport_mode = p_mode and previous.truck_brand = p_brand
      and previous.end_left_reading is not null and previous.end_right_reading is not null then
      p_left := previous.end_left_reading;
      p_right := previous.end_right_reading;
    end if;
    left_liters := public.journey_tank_liters(p_mode, p_brand, 'left', p_left);
    right_liters := public.journey_tank_liters(p_mode, p_brand, 'right', p_right);
    total_liters := left_liters + right_liters;
  end if;

  insert into public.journey_sheets (
    id, driver_id, driver_name, co_driver_name, truck_number, previous_journey_id, start_odometer, start_fuel, transport_mode,
    truck_brand, start_left_reading, start_right_reading, start_left_liters, start_right_liters,
    started_at, start_requested_date, start_date_status
  ) values (
    p_id, p_driver_ids[1], driver_name, crew->>(p_driver_ids[2]::text), p_truck, p_previous_id,
    coalesce(previous.end_odometer, p_odometer),
    total_liters, p_mode, p_brand, p_left, p_right, left_liters, right_liters, start_time, p_start_date, 'confirmed'
  ) returning * into j;

  insert into public.journey_drivers (journey_id, driver_id, driver_name, active)
  select j.id, d.driver_id, crew->>(d.driver_id::text), true from unnest(p_driver_ids) d(driver_id)
  where d.driver_id <> j.driver_id;
  return j;
end;
$$;

create or replace function public.journey_request_start_fuel(p_id uuid, p_left numeric, p_right numeric)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  liters numeric;
begin
  select * into j from public.journey_sheets where id = p_id for update;
  if j.driver_id is distinct from auth.uid() or public.journey_driver_name() is null then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if j.ended_at is not null or j.previous_journey_id is null or j.start_fuel_review is not null then
    raise exception 'journey_edit_conflict';
  end if;
  if j.transport_mode = 'truck' and p_right is null then
    liters := public.journey_validate_fuel_balance(p_left);
    if liters = j.start_fuel then return; end if;
    p_left := null;
  else
    liters := public.journey_tank_liters(j.transport_mode, j.truck_brand, 'left', p_left)
      + public.journey_tank_liters(j.transport_mode, j.truck_brand, 'right', p_right);
    if p_left is not distinct from j.start_left_reading and p_right is not distinct from j.start_right_reading then return; end if;
  end if;
  update public.journey_sheets set start_fuel_review = jsonb_build_object(
    'status', 'pending', 'left', p_left, 'right', p_right, 'total', liters,
    'baseline', start_fuel, 'old_left', start_left_reading, 'old_right', start_right_reading,
    'requested_at', statement_timestamp())
  where id = p_id;
end;
$$;

create or replace function public.journey_decide_start_fuel(p_id uuid, p_approved boolean)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  proposal jsonb;
  left_reading numeric;
  right_reading numeric;
  left_liters numeric;
  right_liters numeric;
  total_liters numeric;
begin
  select * into j from public.journey_sheets where id = p_id for update;
  if j.id is null or not public.journey_can_review_start_fuel(j) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  proposal := j.start_fuel_review;
  if p_approved is null or proposal->>'status' is distinct from 'pending' or j.report_approved_at is not null then
    raise exception 'journey_edit_conflict';
  end if;
  if p_approved then
    if (j.start_fuel, j.start_left_reading, j.start_right_reading) is distinct from
      ((proposal->>'baseline')::numeric, (proposal->>'old_left')::numeric, (proposal->>'old_right')::numeric) then
      raise exception 'journey_edit_conflict';
    end if;
    left_reading := (proposal->>'left')::numeric;
    right_reading := (proposal->>'right')::numeric;
    if left_reading is null and right_reading is null then
      total_liters := public.journey_validate_fuel_balance((proposal->>'total')::numeric);
    else
      left_liters := public.journey_tank_liters(j.transport_mode, j.truck_brand, 'left', left_reading);
      right_liters := public.journey_tank_liters(j.transport_mode, j.truck_brand, 'right', right_reading);
      total_liters := left_liters + right_liters;
    end if;
    update public.journey_sheets set start_left_reading = left_reading, start_right_reading = right_reading,
      start_left_liters = left_liters, start_right_liters = right_liters, start_fuel = total_liters
    where id = p_id;
  end if;
  update public.journey_sheets set start_fuel_review = proposal || jsonb_build_object(
    'status', case when p_approved then 'approved' else 'rejected' end,
    'reviewed_at', statement_timestamp())
  where id = p_id;
end;
$$;

create or replace function public.journey_save_report_progress_internal(
  p_id uuid, p_odometer integer, p_mode text, p_brand text, p_left numeric, p_right numeric,
  p_board_l100 numeric, p_eco_score numeric
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  v_left numeric;
  v_right numeric;
  v_total numeric;
begin
  perform public.journey_check_fleet(p_mode, p_brand);
  select * into j from public.journey_sheets where id = p_id and driver_id = auth.uid() for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if j.ended_at is not null then raise exception 'journey_closed'; end if;
  if j.truck_brand is not null and (j.transport_mode <> p_mode or j.truck_brand <> p_brand) then
    raise exception 'journey_invalid_fleet';
  end if;
  if p_odometer is null or p_odometer < j.start_odometer
    or (p_board_l100 is not null and not (p_board_l100 between 0 and 99999.99))
    or (p_eco_score is not null and not (p_eco_score between 0 and 99999.99)) then
    raise exception 'journey_invalid_progress';
  end if;
  if p_mode = 'truck' and p_right is null then
    v_total := public.journey_validate_fuel_balance(p_left);
    p_left := null;
  else
    v_left := public.journey_tank_liters(p_mode, p_brand, 'left', p_left);
    v_right := public.journey_tank_liters(p_mode, p_brand, 'right', p_right);
    v_total := v_left + v_right;
  end if;
  update public.journey_sheets set report_progress = jsonb_build_object(
    'measured_at', clock_timestamp(), 'odometer', p_odometer,
    'left_reading', p_left, 'right_reading', p_right,
    'fuel', v_total, 'left_liters', v_left, 'right_liters', v_right,
    'transport_mode', p_mode, 'truck_brand', p_brand,
    'board_l100', round(p_board_l100, 2), 'eco_score', round(p_eco_score, 2)
  ) where id = p_id returning * into j;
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
  total_liters numeric;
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
    or (board_l100 is not null and not (board_l100 between 0 and 99999.99))
    or (eco_score is not null and not (eco_score between 0 and 99999.99)) then
    raise exception 'journey_invalid_progress';
  end if;
  perform public.journey_check_report_fleet(v_mode, v_brand);
  if left_reading is null and right_reading is null
    and not (p_progress ?| array['left_reading', 'right_reading']) then
    total_liters := public.journey_validate_fuel_balance((progress->>'fuel')::numeric);
  elsif left_reading is null or right_reading is null then
    raise exception 'journey_invalid_progress';
  else
    left_liters := public.journey_tank_liters(v_mode, v_brand, 'left', left_reading);
    right_liters := public.journey_tank_liters(v_mode, v_brand, 'right', right_reading);
    total_liters := left_liters + right_liters;
  end if;

  update public.journey_sheets
  set report_progress = progress || jsonb_build_object(
    'measured_at', measured_at, 'odometer', odometer, 'left_reading', left_reading, 'right_reading', right_reading,
    'fuel', total_liters, 'left_liters', left_liters, 'right_liters', right_liters,
    'transport_mode', v_mode, 'truck_brand', v_brand, 'board_l100', round(board_l100, 2), 'eco_score', round(eco_score, 2)
  )
  where id = p_id returning * into j;
  return j;
end;
$$;

notify pgrst, 'reload schema';
commit;
