begin;

create function public.journey_is_admin()
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select from public.profiles
    where id = auth.uid() and role = 'admin' and is_active is distinct from false
  )
$$;

revoke all on function public.journey_is_admin() from public, anon, authenticated;
grant execute on function public.journey_is_admin() to authenticated;

create policy journey_sheets_read_admin on public.journey_sheets for select to authenticated
  using ((select public.journey_is_admin()));

create function public.journey_admin_update(p_id uuid, p_expected jsonb, p_changes jsonb)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  edited public.journey_sheets;
  local_time timestamp;
  current_truck text;
begin
  if not public.journey_is_admin() then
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

  select truck_number into current_truck from public.journey_sheets where id = p_id;
  if not found then raise exception 'journey_edit_conflict'; end if;
  perform pg_advisory_xact_lock(hashtextextended('journey:' || current_truck, 0));
  select * into j from public.journey_sheets where id = p_id for update;
  if not found or j.truck_number is distinct from current_truck
    or p_expected is null or not (to_jsonb(j) @> p_expected) then
    raise exception 'journey_edit_conflict';
  end if;

  edited := jsonb_populate_record(j, p_changes - 'started_at' - 'ended_at');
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
    perform public.journey_check_fleet(edited.transport_mode, edited.truck_brand);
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

revoke all on function public.journey_admin_update(uuid, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.journey_admin_update(uuid, jsonb, jsonb) to authenticated;

alter function public.journey_save_report_progress(uuid, integer, text, text, numeric, numeric, numeric, numeric)
  rename to journey_save_report_progress_internal;
revoke all on function public.journey_save_report_progress_internal(uuid, integer, text, text, numeric, numeric, numeric, numeric)
  from public, anon, authenticated;

create function public.journey_save_report_progress(
  p_id uuid, p_odometer integer, p_mode text, p_brand text, p_left numeric, p_right numeric,
  p_board_l100 numeric, p_eco_score numeric
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
begin
  if not public.journey_is_admin() then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  return public.journey_save_report_progress_internal(
    p_id, p_odometer, p_mode, p_brand, p_left, p_right, p_board_l100, p_eco_score
  );
end;
$$;

revoke all on function public.journey_save_report_progress(uuid, integer, text, text, numeric, numeric, numeric, numeric)
  from public, anon, authenticated;
grant execute on function public.journey_save_report_progress(uuid, integer, text, text, numeric, numeric, numeric, numeric)
  to authenticated;

notify pgrst, 'reload schema';
commit;
