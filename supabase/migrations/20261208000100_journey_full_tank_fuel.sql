begin;

alter table public.journey_expenses
  add column full_tank boolean,
  add column fuel_odometer integer,
  add column full_tank_capacity numeric(10,3),
  add constraint journey_expenses_full_tank_fields check (
    (full_tank is null and fuel_odometer is null and full_tank_capacity is null)
    or (expense_type = 'fuel' and full_tank is false and fuel_odometer is null and full_tank_capacity is null)
    or (expense_type = 'fuel' and full_tank is true and fuel_odometer is not null and fuel_odometer >= 0
      and full_tank_capacity is not null and full_tank_capacity between 0.001 and 9999999.999)
  );

create index journey_expenses_latest_full_tank on public.journey_expenses
  (journey_id, recorded_at desc, id desc) where full_tank is true;

alter table public.journey_sheets
  add column end_fuel_calculated boolean not null default false,
  add constraint journey_sheets_calculated_end_tanks check (
    not end_fuel_calculated or (
      ended_at is not null and end_fuel is not null
      and num_nonnulls(end_left_reading, end_right_reading, end_left_liters, end_right_liters) = 0
    )
  );

-- Replace the original check where it exists. Some installations already allow total-only readings.
do $$
begin
  if exists (
    select from pg_catalog.pg_constraint
    where conrelid = 'public.journey_sheets'::regclass and conname = 'journey_sheets_end_tanks'
  ) then
    alter table public.journey_sheets drop constraint journey_sheets_end_tanks,
      add constraint journey_sheets_end_tanks check (
        (num_nonnulls(end_left_reading, end_right_reading, end_left_liters, end_right_liters) = 0
          and (ended_at is null or start_left_reading is null or end_fuel_calculated))
        or (num_nonnulls(end_left_reading, end_right_reading, end_left_liters, end_right_liters) = 4
          and ended_at is not null and truck_brand is not null and end_fuel = end_left_liters + end_right_liters)
      );
  end if;
end;
$$;

create function public.journey_add_fuel_expense(
  p_id uuid, p_journey_id uuid, p_payment text, p_liters numeric, p_amount numeric,
  p_currency text, p_country text, p_photos text[], p_full boolean, p_odometer integer,
  p_capacity numeric, p_manager_id uuid
)
returns public.journey_expenses language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  saved public.journey_expenses;
  capacity numeric;
begin
  select * into j from public.journey_sheets where id = p_journey_id
    and public.journey_assigned_to_me(p_journey_id) for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  select * into saved from public.journey_expenses
    where id = p_id and journey_id = p_journey_id and recorded_by = auth.uid();
  if found then return saved; end if;
  if p_full is null or (p_full and (p_odometer is null or p_odometer < j.start_odometer)) then
    raise exception 'journey_invalid_full_tank';
  end if;
  if p_full then
    if exists (
      select from public.journey_expenses e where e.journey_id = j.id
        and e.full_tank is true and e.fuel_odometer > p_odometer
    ) then raise exception 'journey_invalid_full_tank'; end if;
    if public.journey_approval_mode(j) = 'truck' then
      select left_liters + right_liters into capacity from public.journey_fuel_calibration
      where brand = j.truck_brand::text order by level_cm desc limit 1;
    end if;
    capacity := coalesce(capacity, p_capacity);
    if capacity is null or capacity not between 0.001 and 9999999.999 or p_liters > capacity then
      raise exception 'journey_invalid_full_tank';
    end if;
  end if;
  saved := public.journey_add_expense(p_id, p_journey_id, 'fuel', null, p_payment, p_liters,
    p_amount, p_currency, p_country, p_photos, p_manager_id);
  update public.journey_expenses set full_tank = p_full,
    fuel_odometer = case when p_full then p_odometer end, full_tank_capacity = capacity
  where id = saved.id returning * into saved;
  return saved;
end;
$$;

create function public.journey_finish_calculated_fuel(
  p_id uuid, p_odometer integer, p_full_expense_id uuid, p_board_l100 numeric, p_eco_score numeric,
  p_mode text, p_brand text
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  full_expense public.journey_expenses;
  remaining numeric;
  managed boolean;
begin
  select target.* into j from public.journey_sheets target
  where target.id = p_id and (target.driver_id = auth.uid() or public.journey_report_editable(target))
  for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if j.ended_at is not null then return j; end if;
  if clock_timestamp() < j.started_at then raise exception 'journey_report_cannot_close'; end if;
  managed := public.journey_report_editable(j);
  if p_mode is distinct from public.journey_approval_mode(j)::text
    or (j.truck_brand is not null and p_brand is distinct from j.truck_brand::text) then
    raise exception 'journey_invalid_fleet';
  end if;
  if managed then
    perform public.journey_check_report_fleet(p_mode, p_brand);
  else
    perform public.journey_check_fleet(p_mode, p_brand);
  end if;
  select * into full_expense from public.journey_expenses e
    where e.journey_id = j.id and e.full_tank is true
    order by e.recorded_at desc, e.id desc limit 1;
  if not found or full_expense.id is distinct from p_full_expense_id then
    raise exception 'journey_edit_conflict';
  end if;
  if p_odometer is null or p_odometer < greatest(j.start_odometer, full_expense.fuel_odometer)
    or p_board_l100 is null or p_board_l100 not between 0.01 and 99999.99 then
    raise exception 'journey_invalid_full_tank';
  end if;
  remaining := round(full_expense.full_tank_capacity - (p_odometer - full_expense.fuel_odometer) * p_board_l100 / 100, 3);
  if remaining < 0 then raise exception 'journey_negative_calculated_fuel'; end if;
  j.transport_mode := p_mode;
  j.truck_brand := p_brand;
  update public.journey_sheets set transport_mode = j.transport_mode, truck_brand = j.truck_brand,
    end_odometer = p_odometer, ended_at = clock_timestamp(),
    end_fuel = remaining, end_fuel_calculated = true, report_board_l100 = p_board_l100,
    report_eco_score = case when managed then p_eco_score end
  where id = p_id returning * into j;
  return j;
end;
$$;

create function public.journey_require_calculated_fuel()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if exists (select from public.journey_expenses e where e.journey_id = new.id and e.full_tank is true) then
    raise exception 'journey_calculated_fuel_required';
  end if;
  return new;
end;
$$;

create trigger journey_require_calculated_fuel before update of ended_at on public.journey_sheets
for each row when (old.ended_at is null and new.ended_at is not null and not new.end_fuel_calculated)
execute function public.journey_require_calculated_fuel();

create function public.journey_apply_calculated_fuel_handover()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  previous public.journey_sheets;
begin
  if new.previous_journey_id is not null then
    select * into previous from public.journey_sheets j where j.id = new.previous_journey_id;
    if previous.end_fuel_calculated and previous.truck_number = new.truck_number
      and previous.transport_mode = new.transport_mode and previous.truck_brand = new.truck_brand then
      new.start_fuel := previous.end_fuel;
      new.start_left_reading := null;
      new.start_right_reading := null;
      new.start_left_liters := null;
      new.start_right_liters := null;
    end if;
  end if;
  return new;
end;
$$;

create trigger journey_apply_calculated_fuel_handover before insert on public.journey_sheets
for each row execute function public.journey_apply_calculated_fuel_handover();

create function public.journey_read_calculated_handover(p_truck text, p_mode text, p_managed boolean)
returns table (
  previous_journey_id uuid, start_odometer integer, transport_mode text, truck_brand text,
  start_left_reading numeric, start_right_reading numeric, previous_end_date date, calculated_fuel numeric
)
language sql stable security definer set search_path = ''
as $$
  select h.*, case when j.end_fuel_calculated then j.end_fuel end
  from (
    select x.* from public.journey_report_handover(p_truck, p_mode) x where p_managed
    union all
    select x.* from public.journey_read_start_context(p_truck) x where not p_managed
  ) h left join public.journey_sheets j on j.id = h.previous_journey_id
$$;

revoke all on function public.journey_apply_calculated_fuel_handover(), public.journey_require_calculated_fuel(),
  public.journey_add_fuel_expense(uuid, uuid, text, numeric, numeric, text, text, text[], boolean, integer, numeric, uuid),
  public.journey_finish_calculated_fuel(uuid, integer, uuid, numeric, numeric, text, text),
  public.journey_read_calculated_handover(text, text, boolean) from public, anon, authenticated;
grant execute on function
  public.journey_add_fuel_expense(uuid, uuid, text, numeric, numeric, text, text, text[], boolean, integer, numeric, uuid),
  public.journey_finish_calculated_fuel(uuid, integer, uuid, numeric, numeric, text, text),
  public.journey_read_calculated_handover(text, text, boolean) to authenticated;

notify pgrst, 'reload schema';
commit;
