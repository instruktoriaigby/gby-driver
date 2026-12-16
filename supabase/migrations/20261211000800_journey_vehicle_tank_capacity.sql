begin;

create table public.journey_vehicle_tank_capacities (
  transport_mode text not null check (transport_mode in ('car_transporter', 'truck')),
  truck_number text not null,
  capacity numeric(10,3) not null check (capacity between 0.001 and 9999999.999),
  primary key (transport_mode, truck_number)
);

alter table public.journey_vehicle_tank_capacities enable row level security;
revoke all on public.journey_vehicle_tank_capacities from public, anon, authenticated;

alter table public.journey_expenses
  drop constraint journey_expenses_full_tank_fields,
  add constraint journey_expenses_full_tank_fields check (
    (full_tank is null and fuel_odometer is null and full_tank_capacity is null)
    or (expense_type = 'fuel' and full_tank is false and fuel_odometer is null and full_tank_capacity is null)
    or (expense_type = 'fuel' and full_tank is true and fuel_odometer is not null and fuel_odometer >= 0
      and (full_tank_capacity is null or full_tank_capacity between 0.001 and 9999999.999))
  );

create function public.journey_get_vehicle_tank_capacity(p_id uuid)
returns numeric language sql stable security definer set search_path = ''
as $$
  select c.capacity
  from public.journey_sheets j
  join public.journey_vehicle_tank_capacities c
    on c.transport_mode = public.journey_approval_mode(j) and c.truck_number = j.truck_number
  where j.id = p_id and public.journey_report_editable(j)
$$;

create function public.journey_set_vehicle_tank_capacity(p_id uuid, p_capacity numeric, p_expected numeric)
returns numeric language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  fleet text;
  current_capacity numeric;
begin
  select * into j from public.journey_sheets where id = p_id and public.journey_report_editable(j) for share;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if p_capacity is null or p_capacity not between 0.001 and 9999999.999 or p_capacity <> round(p_capacity, 3) then
    raise exception 'journey_invalid_full_tank';
  end if;

  fleet := public.journey_approval_mode(j);
  perform pg_advisory_xact_lock(hashtextextended('journey-tank-capacity:' || fleet || ':' || j.truck_number, 0));
  select c.capacity into current_capacity from public.journey_vehicle_tank_capacities c
  where c.transport_mode = fleet and c.truck_number = j.truck_number;
  if current_capacity is distinct from p_expected and current_capacity is distinct from p_capacity then
    raise exception 'journey_edit_conflict';
  end if;

  if exists (
    select from public.journey_expenses e join public.journey_sheets t on t.id = e.journey_id
    where t.truck_number = j.truck_number and public.journey_approval_mode(t) = fleet
      and e.full_tank is true and e.full_tank_capacity is null and e.quantity_liters > p_capacity
  ) then raise exception 'journey_tank_capacity_below_purchase'; end if;

  insert into public.journey_vehicle_tank_capacities (transport_mode, truck_number, capacity)
  values (fleet, j.truck_number, p_capacity)
  on conflict (transport_mode, truck_number) do update set capacity = excluded.capacity;

  update public.journey_expenses e set full_tank_capacity = p_capacity
  from public.journey_sheets t
  where t.id = e.journey_id and t.truck_number = j.truck_number and public.journey_approval_mode(t) = fleet
    and e.full_tank is true and e.full_tank_capacity is null;
  return p_capacity;
end;
$$;

revoke all on function public.journey_get_vehicle_tank_capacity(uuid),
  public.journey_set_vehicle_tank_capacity(uuid, numeric, numeric) from public, anon, authenticated;
grant execute on function public.journey_get_vehicle_tank_capacity(uuid),
  public.journey_set_vehicle_tank_capacity(uuid, numeric, numeric) to authenticated;

create or replace function public.journey_add_fuel_expense(
  p_id uuid, p_journey_id uuid, p_payment text, p_liters numeric, p_amount numeric,
  p_currency text, p_country text, p_photos text[], p_full boolean, p_odometer integer,
  p_capacity numeric, p_manager_id uuid
)
returns public.journey_expenses language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  saved public.journey_expenses;
  fleet text;
  tank_capacity numeric;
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
    fleet := public.journey_approval_mode(j);
    perform pg_advisory_xact_lock(hashtextextended('journey-tank-capacity:' || fleet || ':' || j.truck_number, 0));
    select c.capacity into tank_capacity from public.journey_vehicle_tank_capacities c
    where c.transport_mode = fleet and c.truck_number = j.truck_number;
    if tank_capacity is null and fleet = 'truck' then
      select left_liters + right_liters into tank_capacity from public.journey_fuel_calibration
      where brand = j.truck_brand::text order by level_cm desc limit 1;
    end if;
    if p_liters > tank_capacity then raise exception 'journey_invalid_full_tank'; end if;
  end if;

  saved := public.journey_add_expense(p_id, p_journey_id, 'fuel', null, p_payment, p_liters,
    p_amount, p_currency, p_country, p_photos, p_manager_id);
  update public.journey_expenses set full_tank = p_full,
    fuel_odometer = case when p_full then p_odometer end, full_tank_capacity = tank_capacity
  where id = saved.id returning * into saved;
  return saved;
end;
$$;

create or replace function public.journey_full_tank_comparison(p_id uuid)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('odometer', f.fuel_odometer, 'purchased', extra.liters,
    'capacity', f.full_tank_capacity,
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
  where j.id = p_id and exists (
    select from public.profiles p where p.id = auth.uid() and p.is_active is distinct from false
      and p.role::text = case public.journey_approval_mode(j)
        when 'car_transporter' then 'instructor' when 'truck' then 'truck_instructor' end
  )
$$;

notify pgrst, 'reload schema';
commit;
