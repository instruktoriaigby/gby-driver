begin;

create table public.journey_drivers (
  journey_id uuid not null references public.journey_sheets(id),
  driver_id uuid not null references auth.users(id),
  driver_name text not null,
  active boolean not null,
  primary key (journey_id, driver_id)
);
create unique index journey_drivers_one_active on public.journey_drivers (driver_id) where active;
alter table public.journey_drivers enable row level security;
revoke all on public.journey_drivers from public, anon, authenticated;

insert into public.journey_drivers (journey_id, driver_id, driver_name, active)
select j.id, j.driver_id, j.driver_name, j.ended_at is null from public.journey_sheets j;

create function public.journey_sync_drivers()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    insert into public.journey_drivers (journey_id, driver_id, driver_name, active)
    values (new.id, new.driver_id, new.driver_name, new.ended_at is null);
  else
    if new.ended_at is distinct from old.ended_at then
      update public.journey_drivers set active = new.ended_at is null where journey_id = new.id;
    end if;
    if new.driver_name is distinct from old.driver_name then
      update public.journey_drivers set driver_name = new.driver_name
      where journey_id = new.id and driver_id = new.driver_id;
    end if;
  end if;
  return new;
end;
$$;

create trigger journey_sync_drivers after insert or update of ended_at, driver_name on public.journey_sheets
for each row execute function public.journey_sync_drivers();

alter table public.journey_expenses add column recorded_by uuid default auth.uid() references auth.users(id);
update public.journey_expenses e set recorded_by = j.driver_id from public.journey_sheets j where e.journey_id = j.id;
alter table public.journey_expenses alter column recorded_by set not null;

create function public.journey_assigned_to_me(p_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select public.journey_driver_name() is not null and exists (
    select from public.journey_drivers d where d.journey_id = p_id and d.driver_id = auth.uid()
  )
$$;

create function public.journey_assigned(public.journey_sheets)
returns boolean language sql stable security definer set search_path = ''
as $$
  select public.journey_assigned_to_me($1.id)
$$;

create function public.journey_report_fleet(public.journey_sheets)
returns text language sql stable security definer set search_path = ''
as $$
  select public.journey_approval_mode($1)
$$;

create policy journey_sheets_read_assigned on public.journey_sheets for select to authenticated
using (public.journey_assigned_to_me(id));

drop policy journey_expenses_read_own on public.journey_expenses;
create policy journey_expenses_read_own on public.journey_expenses for select to authenticated
using ((recorded_by = (select auth.uid()) and public.journey_assigned_to_me(journey_id))
  or public.journey_can_review_trip(journey_id));

create function public.journey_report_driver_list(p_id uuid)
returns table (driver_id uuid, driver_name text) language sql stable security definer set search_path = ''
as $$
  select d.driver_id, d.driver_name
  from public.journey_drivers d join public.journey_sheets j on j.id = d.journey_id
  where j.id = p_id and (public.journey_assigned_to_me(j.id) or public.journey_can_review_trip(j.id))
  order by (d.driver_id = j.driver_id) desc, d.driver_name, d.driver_id
$$;

create function public.journey_assignable_drivers(p_mode text)
returns table (driver_id uuid, driver_name text) language sql stable security definer set search_path = ''
as $$
  select p.id, coalesce(nullif(btrim(p.full_name), ''), u.email::text, p.id::text)
  from public.profiles p join auth.users u on u.id = p.id
  where p_mode = any (public.journey_report_modes()) and p.is_active is distinct from false
    and ((p_mode = 'car_transporter' and p.role::text in ('driver', 'master_driver'))
      or (p_mode = 'truck' and p.role::text in ('truck_driver', 'truck_master_driver')))
    and not exists (select from public.journey_drivers d where d.driver_id = p.id and d.active)
  order by 2, p.id
$$;

create function public.journey_report_handover(p_truck text, p_mode text)
returns table (
  previous_journey_id uuid, start_odometer integer, transport_mode text, truck_brand text,
  start_left_reading numeric, start_right_reading numeric, previous_end_date date
)
language plpgsql stable security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
begin
  if p_mode is null or not (p_mode = any (public.journey_report_modes())) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  select * into j from public.journey_sheets s where s.truck_number = p_truck
    order by s.ended_at desc nulls first, s.id desc limit 1;
  if not found then return; end if;
  if not public.journey_report_editable(j) then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if j.ended_at is null then raise exception 'journey_truck_open'; end if;
  return query select j.id, j.end_odometer, j.transport_mode, j.truck_brand,
    j.end_left_reading, j.end_right_reading, (j.ended_at at time zone 'Europe/Vilnius')::date;
end;
$$;

create function public.journey_create_report(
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
  if previous.transport_mode = p_mode and previous.truck_brand = p_brand
    and previous.end_left_reading is not null and previous.end_right_reading is not null then
    p_left := previous.end_left_reading;
    p_right := previous.end_right_reading;
  end if;
  left_liters := public.journey_tank_liters(p_mode, p_brand, 'left', p_left);
  right_liters := public.journey_tank_liters(p_mode, p_brand, 'right', p_right);

  insert into public.journey_sheets (
    id, driver_id, driver_name, co_driver_name, truck_number, previous_journey_id, start_odometer, start_fuel, transport_mode,
    truck_brand, start_left_reading, start_right_reading, start_left_liters, start_right_liters,
    started_at, start_requested_date, start_date_status
  ) values (
    p_id, p_driver_ids[1], driver_name, crew->>(p_driver_ids[2]::text), p_truck, p_previous_id,
    coalesce(previous.end_odometer, p_odometer),
    left_liters + right_liters, p_mode, p_brand, p_left, p_right, left_liters, right_liters, start_time, p_start_date, 'confirmed'
  ) returning * into j;

  insert into public.journey_drivers (journey_id, driver_id, driver_name, active)
  select j.id, d.driver_id, crew->>(d.driver_id::text), true from unnest(p_driver_ids) d(driver_id)
  where d.driver_id <> j.driver_id;
  return j;
end;
$$;

create function public.journey_close_report(
  p_id uuid, p_odometer integer, p_mode text, p_brand text, p_left numeric, p_right numeric,
  p_board_l100 numeric, p_eco_score numeric
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  left_liters numeric;
  right_liters numeric;
begin
  select target.* into j from public.journey_sheets target
  where target.id = p_id and public.journey_report_editable(target) for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if j.ended_at is not null then return j; end if;
  if j.start_date_status = 'pending' or clock_timestamp() < j.started_at then raise exception 'journey_report_cannot_close'; end if;
  if p_mode is distinct from public.journey_approval_mode(j)
    or (j.truck_brand is not null and p_brand is distinct from j.truck_brand) then
    raise exception 'journey_invalid_fleet';
  end if;
  perform public.journey_check_report_fleet(p_mode, p_brand);
  left_liters := public.journey_tank_liters(p_mode, p_brand, 'left', p_left);
  right_liters := public.journey_tank_liters(p_mode, p_brand, 'right', p_right);
  update public.journey_sheets
  set transport_mode = p_mode, truck_brand = p_brand, end_odometer = p_odometer,
    end_left_reading = p_left, end_right_reading = p_right, end_left_liters = left_liters,
    end_right_liters = right_liters, end_fuel = left_liters + right_liters, ended_at = clock_timestamp(),
    report_board_l100 = p_board_l100, report_eco_score = p_eco_score
  where id = p_id returning * into j;
  return j;
end;
$$;

create or replace function public.journey_add_expense(
  p_id uuid, p_journey_id uuid, p_type text, p_description text, p_payment text,
  p_liters numeric, p_amount numeric, p_currency text, p_country text, p_photos text[]
)
returns public.journey_expenses language plpgsql security definer set search_path = ''
as $$
declare
  v_driver uuid := auth.uid();
  v_journey public.journey_sheets;
  v_expense public.journey_expenses;
  v_photos text[] := coalesce(p_photos, '{}');
begin
  if public.journey_driver_name() is null then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  select * into v_journey
    from public.journey_sheets where id = p_journey_id and public.journey_assigned_to_me(p_journey_id) for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  select * into v_expense from public.journey_expenses where id = p_id and journey_id = p_journey_id and recorded_by = v_driver;
  if found then return v_expense; end if;
  if v_journey.ended_at is not null then raise exception 'journey_closed'; end if;

  if p_payment = 'personal' then
    if cardinality(v_photos) = 0 then raise exception 'journey_expense_document_required'; end if;
    perform pg_advisory_xact_lock(hashtextextended('journey_expense_document:' || p_id::text, 0));
    if cardinality(v_photos) <> (
      select count(*) from storage.objects o
      where o.bucket_id = 'journey-expense-documents' and o.owner_id = v_driver::text
        and o.name = any (v_photos)
        and storage.foldername(o.name) = array[v_driver::text, p_id::text]
    ) then
      raise exception 'journey_expense_document_invalid';
    end if;
  elsif cardinality(v_photos) > 0 then
    raise exception 'journey_expense_document_invalid';
  end if;

  insert into public.journey_expenses (
    id, journey_id, expense_type, description, payment_method, quantity_liters, amount, currency, country,
    document_photo_paths
  ) values (
    p_id, p_journey_id, p_type, nullif(btrim(p_description), ''), p_payment, p_liters, p_amount, p_currency, p_country,
    v_photos
  )
  returning * into v_expense;
  return v_expense;
end;
$$;

create or replace function public.journey_add_expense(
  p_id uuid, p_journey_id uuid, p_type text, p_description text, p_payment text,
  p_liters numeric, p_amount numeric, p_currency text, p_country text
)
returns public.journey_expenses language sql security definer set search_path = ''
as $$
  select public.journey_add_expense(
    p_id, p_journey_id, p_type, p_description, p_payment, p_liters, p_amount, p_currency, p_country, '{}'::text[]
  )
$$;

revoke all on function public.journey_sync_drivers() from public, anon, authenticated;
revoke all on function public.journey_assigned_to_me(uuid), public.journey_assigned(public.journey_sheets),
  public.journey_report_fleet(public.journey_sheets),
  public.journey_report_driver_list(uuid), public.journey_assignable_drivers(text), public.journey_report_handover(text, text),
  public.journey_create_report(uuid, text, uuid, integer, text, text, numeric, numeric, date, uuid[]),
  public.journey_close_report(uuid, integer, text, text, numeric, numeric, numeric, numeric)
  from public, anon, authenticated;
grant execute on function public.journey_assigned_to_me(uuid), public.journey_assigned(public.journey_sheets),
  public.journey_report_fleet(public.journey_sheets),
  public.journey_report_driver_list(uuid), public.journey_assignable_drivers(text), public.journey_report_handover(text, text),
  public.journey_create_report(uuid, text, uuid, integer, text, text, numeric, numeric, date, uuid[]),
  public.journey_close_report(uuid, integer, text, text, numeric, numeric, numeric, numeric) to authenticated;

create or replace function public.journey_pending_expenses()
returns table (expense jsonb, truck_number text, driver_name text, transport_mode text)
language sql stable security definer set search_path = ''
as $$
  select to_jsonb(e), j.truck_number, d.driver_name, public.journey_approval_mode(j)
  from public.journey_expenses e
  join public.journey_sheets j on j.id = e.journey_id
  join public.journey_drivers d on d.journey_id = e.journey_id and d.driver_id = e.recorded_by
  where (e.payment_method = 'personal' or e.expense_type = 'fine') and e.approved_at is null
    and e.recorded_by <> auth.uid()
    and public.journey_approval_mode(j) = any ((select public.journey_expense_approval_modes())::text[])
  order by e.recorded_at, e.id
$$;

create or replace function public.journey_resolved_expenses()
returns table (expense jsonb, truck_number text, driver_name text, transport_mode text)
language sql stable security definer set search_path = ''
as $$
  select to_jsonb(e), j.truck_number, d.driver_name, public.journey_approval_mode(j)
  from public.journey_expenses e
  join public.journey_sheets j on j.id = e.journey_id
  join public.journey_drivers d on d.journey_id = e.journey_id and d.driver_id = e.recorded_by
  where (e.payment_method = 'personal' or e.expense_type = 'fine') and e.approved_at is not null
    and e.recorded_by <> auth.uid()
    and public.journey_approval_mode(j) = any ((select public.journey_expense_approval_modes())::text[])
  order by e.approved_at desc, e.id desc
$$;

create or replace function public.journey_decide_expense(
  p_id uuid, p_decision text, p_amount numeric, p_expected_approved_at timestamptz
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  modes text[] := public.journey_expense_approval_modes();
  expense public.journey_expenses;
  approved_amount numeric;
  approver_name text;
begin
  if p_decision is null or p_decision not in ('compensate', 'do_not_compensate') then
    raise exception 'journey_invalid_expense_decision';
  end if;
  if cardinality(modes) = 0 then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  select e.* into expense
  from public.journey_expenses e join public.journey_sheets j on j.id = e.journey_id
  where e.id = p_id and (e.payment_method = 'personal' or e.expense_type = 'fine')
    and e.recorded_by <> actor and public.journey_approval_mode(j) = any (modes)
  for share of j for update of e;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  if p_decision = 'compensate' then
    approved_amount := coalesce(p_amount, expense.amount);
    if approved_amount not between 0.01 and expense.amount or approved_amount <> round(approved_amount, 2) then
      raise exception 'journey_invalid_compensation_amount';
    end if;
  elsif p_amount is not null then
    raise exception 'journey_invalid_compensation_amount';
  end if;

  if expense.approval_decision = p_decision and expense.compensated_amount is not distinct from approved_amount then
    return;
  end if;
  if expense.approved_at is distinct from p_expected_approved_at then
    raise exception 'journey_expense_already_decided';
  end if;

  select coalesce(nullif(btrim(p.full_name), ''), nullif(auth.jwt()->>'email', ''), actor::text)
  into approver_name from public.profiles p where p.id = actor;
  update public.journey_expenses
  set approved_at = clock_timestamp(), approved_by = actor, approved_by_name = approver_name,
      approval_decision = p_decision, compensated_amount = approved_amount
  where id = p_id;
end;
$$;

notify pgrst, 'reload schema';
commit;
