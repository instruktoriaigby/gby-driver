begin;

create function public.journey_admin_update_expense(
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
  if not public.journey_is_admin() then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if jsonb_typeof(p_changes) is distinct from 'object'
    or p_changes - array[
      'expense_type', 'description', 'payment_method', 'quantity_liters', 'amount', 'currency', 'country', 'recorded_at'
    ] <> '{}'::jsonb then
    raise exception 'journey_invalid_edit';
  end if;

  select * into e from public.journey_expenses where id = p_id for update;
  if not found or jsonb_typeof(p_expected) is distinct from 'object'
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

create function public.journey_admin_update(p_id uuid, p_expected jsonb, p_changes jsonb, p_progress jsonb)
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
  perform public.journey_check_fleet(v_mode, v_brand);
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

revoke all on function public.journey_admin_update_expense(uuid, jsonb, jsonb, boolean),
  public.journey_admin_update(uuid, jsonb, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.journey_admin_update_expense(uuid, jsonb, jsonb, boolean),
  public.journey_admin_update(uuid, jsonb, jsonb, jsonb) to authenticated;

notify pgrst, 'reload schema';
commit;
