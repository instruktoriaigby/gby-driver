begin;

alter table public.journey_sheets add column start_fuel_review jsonb;
alter table public.journey_sheets drop constraint if exists journey_sheets_end_tanks,
  add constraint journey_sheets_end_tanks check (
    num_nonnulls(end_left_reading, end_right_reading, end_left_liters, end_right_liters) = 0
    or (num_nonnulls(end_left_reading, end_right_reading, end_left_liters, end_right_liters) = 4
      and ended_at is not null and truck_brand is not null and end_fuel = end_left_liters + end_right_liters)
  );
drop trigger if exists journey_require_calculated_fuel on public.journey_sheets;
revoke execute on function public.journey_finish_calculated_fuel(uuid, integer, uuid, numeric, numeric, text, text)
  from public, anon, authenticated;

create or replace function public.journey_apply_calculated_fuel_handover()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  previous public.journey_sheets;
begin
  select * into previous from public.journey_sheets where id = new.previous_journey_id;
  if previous.end_fuel is not null and previous.end_left_reading is null and previous.truck_number = new.truck_number
    and previous.transport_mode = new.transport_mode and previous.truck_brand = new.truck_brand then
    new.start_fuel := previous.end_fuel;
    new.start_left_reading := null;
    new.start_right_reading := null;
    new.start_left_liters := null;
    new.start_right_liters := null;
  end if;
  return new;
end;
$$;

create or replace function public.journey_read_calculated_handover(p_truck text, p_mode text, p_managed boolean)
returns table (
  previous_journey_id uuid, start_odometer integer, transport_mode text, truck_brand text,
  start_left_reading numeric, start_right_reading numeric, previous_end_date date, calculated_fuel numeric
)
language sql stable security definer set search_path = ''
as $$
  select h.*, case when j.end_left_reading is null then j.end_fuel end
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
begin
  perform public.journey_check_fleet(p_mode, p_brand);
  -- The original write handles authorization, retries and serializes starts for the truck.
  -- The aggregate is filled below in the same transaction as the per-tank readings.
  v_journey := public.journey_start(p_id, p_truck, p_co_driver, p_previous_id, p_odometer, 0);
  if v_journey.truck_brand is not null then return v_journey; end if;
  select * into v_previous from public.journey_sheets where id = v_journey.previous_journey_id;
  if v_previous.transport_mode = p_mode and v_previous.truck_brand = p_brand
    and v_previous.end_left_reading is not null and v_previous.end_right_reading is not null then
    p_left := v_previous.end_left_reading;
    p_right := v_previous.end_right_reading;
    v_left := v_previous.end_left_liters;
    v_right := v_previous.end_right_liters;
  elsif v_previous.transport_mode = p_mode and v_previous.truck_brand = p_brand
    and v_previous.end_fuel is not null then
    p_left := null;
    p_right := null;
  else
    v_left := public.journey_tank_liters(p_mode, p_brand, 'left', p_left);
    v_right := public.journey_tank_liters(p_mode, p_brand, 'right', p_right);
  end if;
  update public.journey_sheets
    set transport_mode = p_mode, truck_brand = p_brand,
      start_left_reading = p_left, start_right_reading = p_right,
      start_left_liters = v_left, start_right_liters = v_right, start_fuel = coalesce(v_left + v_right, v_previous.end_fuel)
    where id = v_journey.id returning * into v_journey;
  return v_journey;
end;
$$;

create function public.journey_finish_measured(
  p_id uuid, p_odometer integer, p_mode text, p_brand text, p_left numeric, p_right numeric, p_total numeric,
  p_board_l100 numeric, p_eco_score numeric
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  left_liters numeric;
  right_liters numeric;
  managed boolean;
begin
  select * into j from public.journey_sheets where id = p_id for update;
  managed := public.journey_report_editable(j);
  if j.id is null or (managed is not true and (j.driver_id is distinct from auth.uid() or public.journey_driver_name() is null)) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if managed is not true and (p_board_l100 is not null or p_eco_score is not null) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if j.ended_at is not null then return j; end if;
  if clock_timestamp() < j.started_at or p_odometer is null or p_odometer < j.start_odometer then
    raise exception 'journey_report_cannot_close';
  end if;
  if p_mode is distinct from public.journey_approval_mode(j)
    or (j.truck_brand is not null and p_brand is distinct from j.truck_brand) then
    raise exception 'journey_invalid_fleet';
  end if;
  if managed then perform public.journey_check_report_fleet(p_mode, p_brand);
  else perform public.journey_check_fleet(p_mode, p_brand); end if;
  if p_total is null then
    left_liters := public.journey_tank_liters(p_mode, p_brand, 'left', p_left);
    right_liters := public.journey_tank_liters(p_mode, p_brand, 'right', p_right);
  elsif p_left is not null or p_right is not null or p_total not between 0 and 9999999.999 or p_total <> round(p_total, 3) then
    raise exception 'journey_invalid_fuel';
  end if;
  update public.journey_sheets
  set transport_mode = p_mode, truck_brand = p_brand, end_odometer = p_odometer, ended_at = clock_timestamp(),
    end_left_reading = p_left, end_right_reading = p_right, end_left_liters = left_liters, end_right_liters = right_liters,
    end_fuel = coalesce(p_total, left_liters + right_liters), end_fuel_calculated = false,
    report_board_l100 = coalesce(p_board_l100, report_board_l100),
    report_eco_score = coalesce(p_eco_score, report_eco_score)
  where id = p_id returning * into j;
  return j;
end;
$$;

create function public.journey_request_start_fuel(p_id uuid, p_left numeric, p_right numeric)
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
  liters := public.journey_tank_liters(j.transport_mode, j.truck_brand, 'left', p_left)
    + public.journey_tank_liters(j.transport_mode, j.truck_brand, 'right', p_right);
  if p_left is not distinct from j.start_left_reading and p_right is not distinct from j.start_right_reading then return; end if;
  update public.journey_sheets set start_fuel_review = jsonb_build_object(
    'status', 'pending', 'left', p_left, 'right', p_right, 'total', liters,
    'baseline', start_fuel, 'old_left', start_left_reading, 'old_right', start_right_reading,
    'requested_at', statement_timestamp())
  where id = p_id;
end;
$$;

create function public.journey_can_review_start_fuel(j public.journey_sheets)
returns boolean language sql stable set search_path = ''
as $$
  select public.journey_is_admin() or (
    public.journey_can_review_start_date(public.journey_approval_mode(j))
    and coalesce(public.journey_routed_instructor(public.journey_approval_mode(j), j.driver_id), auth.uid()) = auth.uid())
$$;

create function public.journey_start_with_fuel_review(
  p_id uuid, p_truck text, p_co_driver text, p_previous_id uuid, p_odometer integer,
  p_mode text, p_brand text, p_left numeric, p_right numeric, p_start_date date, p_basis text,
  p_corrected_left numeric, p_corrected_right numeric
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
begin
  j := public.journey_start_v3(p_id, p_truck, p_co_driver, p_previous_id, p_odometer,
    p_mode, p_brand, p_left, p_right, p_start_date, p_basis);
  if num_nonnulls(p_corrected_left, p_corrected_right) > 0 and j.start_fuel_review is null then
    perform public.journey_request_start_fuel(j.id, p_corrected_left, p_corrected_right);
    select * into j from public.journey_sheets where id = j.id;
  end if;
  return j;
end;
$$;

create function public.journey_pending_start_fuel()
returns table (id uuid, truck_number text, driver_name text, transport_mode text, start_fuel_review jsonb)
language sql stable security definer set search_path = ''
as $$
  select j.id, j.truck_number, j.driver_name, public.journey_approval_mode(j), j.start_fuel_review
  from public.journey_sheets j
  where j.start_fuel_review->>'status' = 'pending' and public.journey_can_review_start_fuel(j)
  order by j.start_fuel_review->>'requested_at', j.id
$$;

create function public.journey_decide_start_fuel(p_id uuid, p_approved boolean)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  proposal jsonb;
  left_reading numeric;
  right_reading numeric;
  left_liters numeric;
  right_liters numeric;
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
    left_liters := public.journey_tank_liters(j.transport_mode, j.truck_brand, 'left', left_reading);
    right_liters := public.journey_tank_liters(j.transport_mode, j.truck_brand, 'right', right_reading);
    update public.journey_sheets set start_left_reading = left_reading, start_right_reading = right_reading,
      start_left_liters = left_liters, start_right_liters = right_liters, start_fuel = left_liters + right_liters
    where id = p_id;
  end if;
  update public.journey_sheets set start_fuel_review = proposal || jsonb_build_object(
    'status', case when p_approved then 'approved' else 'rejected' end,
    'reviewed_at', statement_timestamp())
  where id = p_id;
end;
$$;

create function public.journey_check_start_fuel_review()
returns trigger language plpgsql set search_path = ''
as $$
begin
  if new.report_approved_at is not null and new.start_fuel_review->>'status' = 'pending' then
    raise exception 'journey_start_fuel_review_pending';
  end if;
  return new;
end;
$$;
create trigger journey_check_start_fuel_review before update of report_approved_at on public.journey_sheets
for each row execute function public.journey_check_start_fuel_review();

create function public.journey_full_tank_comparison(p_id uuid)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('odometer', f.fuel_odometer, 'purchased', extra.liters,
    'calculated', case when j.end_odometer >= f.fuel_odometer and j.report_board_l100 > 0 then
      round(f.full_tank_capacity + extra.liters - (j.end_odometer - f.fuel_odometer) * j.report_board_l100 / 100, 3)
    end)
  from public.journey_sheets j
  cross join lateral (
    select e.* from public.journey_expenses e
    where e.journey_id = j.id and e.full_tank is true and e.recorded_at <= j.ended_at
    order by e.fuel_odometer desc, e.recorded_at desc, e.id desc limit 1
  ) f
  cross join lateral (
    select coalesce(sum(e.quantity_liters), 0) as liters from public.journey_expenses e
    where e.journey_id = j.id and e.expense_type = 'fuel'
      and (e.recorded_at, e.id) > (f.recorded_at, f.id) and e.recorded_at <= j.ended_at
  ) extra
  where j.id = p_id and public.journey_report_editable(j)
$$;

revoke all on function public.journey_finish_measured(uuid, integer, text, text, numeric, numeric, numeric, numeric, numeric),
  public.journey_request_start_fuel(uuid, numeric, numeric), public.journey_can_review_start_fuel(public.journey_sheets),
  public.journey_start_with_fuel_review(uuid, text, text, uuid, integer, text, text, numeric, numeric, date, text, numeric, numeric),
  public.journey_pending_start_fuel(), public.journey_decide_start_fuel(uuid, boolean),
  public.journey_full_tank_comparison(uuid), public.journey_check_start_fuel_review() from public, anon, authenticated;
grant execute on function public.journey_finish_measured(uuid, integer, text, text, numeric, numeric, numeric, numeric, numeric),
  public.journey_request_start_fuel(uuid, numeric, numeric), public.journey_pending_start_fuel(),
  public.journey_start_with_fuel_review(uuid, text, text, uuid, integer, text, text, numeric, numeric, date, text, numeric, numeric),
  public.journey_decide_start_fuel(uuid, boolean), public.journey_full_tank_comparison(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
