begin;

create table public.journey_sheets (
  id uuid primary key,
  driver_id uuid not null default auth.uid() references auth.users(id),
  driver_name text not null,
  co_driver_name text check (char_length(co_driver_name) <= 120),
  truck_number text not null check (truck_number ~ '^[A-Z0-9]{2,20}$'),
  previous_journey_id uuid unique references public.journey_sheets(id),
  start_odometer integer not null check (start_odometer >= 0),
  start_fuel numeric(10,3) not null check (start_fuel between 0 and 9999999.999),
  end_odometer integer check (end_odometer >= start_odometer),
  end_fuel numeric(10,3) check (end_fuel between 0 and 9999999.999),
  started_at timestamptz not null default clock_timestamp(),
  ended_at timestamptz,
  check (
    (ended_at is null and end_odometer is null and end_fuel is null)
    or (ended_at is not null and end_odometer is not null and end_fuel is not null)
  )
);

create unique index journey_sheets_open_truck on public.journey_sheets (truck_number)
  where ended_at is null;
create unique index journey_sheets_open_driver on public.journey_sheets (driver_id)
  where ended_at is null;
create index journey_sheets_truck_handover on public.journey_sheets (truck_number, ended_at desc)
  where ended_at is not null;
create index journey_sheets_driver_history on public.journey_sheets (driver_id, started_at desc, id desc);

create table public.journey_expenses (
  id uuid primary key,
  journey_id uuid not null references public.journey_sheets(id),
  expense_type text not null check (expense_type in (
    'fuel', 'adblue', 'road', 'bridge', 'tunnel', 'fine', 'parking', 'wash', 'service', 'other'
  )),
  description text check (char_length(description) <= 250),
  payment_method text not null check (payment_method in ('fuel_card', 'ew_credit', 'personal')),
  quantity_liters numeric(10,3),
  amount numeric(12,2) not null check (amount between 0.01 and 9999999999.99),
  currency text not null check (currency in (
    'EUR', 'GBP', 'PLN', 'CZK', 'HUF', 'RON', 'CHF', 'NOK', 'SEK', 'DKK', 'ISK',
    'ALL', 'BAM', 'BYN', 'GEL', 'MDL', 'MKD', 'RSD', 'RUB', 'TRY', 'UAH', 'AMD', 'AZN'
  )),
  country text not null check (country in (
    'AD','AL','AM','AT','AZ','BA','BE','BG','BY','CH','CY','CZ','DE','DK','EE','ES',
    'FI','FR','GB','GE','GR','HR','HU','IE','IS','IT','LI','LT','LU','LV','MC','MD',
    'ME','MK','MT','NL','NO','PL','PT','RO','RS','RU','SE','SI','SK','SM','TR','UA','VA','XK'
  )),
  recorded_at timestamptz not null default clock_timestamp(),
  check (expense_type <> 'other' or nullif(btrim(description), '') is not null),
  check (
    (expense_type in ('fuel', 'adblue') and quantity_liters is not null and quantity_liters between 0.001 and 9999999.999)
    or (expense_type not in ('fuel', 'adblue') and quantity_liters is null)
  )
);

create index journey_expenses_journey_date on public.journey_expenses (journey_id, recorded_at desc, id desc);
alter table public.journey_sheets enable row level security;
alter table public.journey_expenses enable row level security;

create function public.journey_driver_name()
returns text language sql stable security definer set search_path = ''
as $$
  select coalesce(nullif(btrim(p.full_name), ''), nullif(auth.jwt()->>'email', ''), p.id::text)
  from public.profiles p
  where p.id = auth.uid()
    and p.is_active is distinct from false
    and p.role in ('driver', 'master_driver', 'truck_driver', 'truck_master_driver')
$$;

create policy journey_sheets_read_own on public.journey_sheets for select to authenticated
  using (driver_id = (select auth.uid()) and (select public.journey_driver_name()) is not null);
create policy journey_expenses_read_own on public.journey_expenses for select to authenticated
  using (exists (select from public.journey_sheets j where j.id = journey_id));

revoke all on public.journey_sheets, public.journey_expenses from public, anon, authenticated;
grant select on public.journey_sheets, public.journey_expenses to authenticated;

create function public.journey_read_handover(p_truck text)
returns table (previous_journey_id uuid, start_odometer integer, start_fuel numeric)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if public.journey_driver_name() is null then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if exists (select from public.journey_sheets j where j.truck_number = p_truck and j.ended_at is null) then
    raise exception 'journey_truck_open';
  end if;
  return query
    select j.id, j.end_odometer, j.end_fuel
    from public.journey_sheets j
    where j.truck_number = p_truck and j.ended_at is not null
    order by j.ended_at desc
    limit 1;
end;
$$;

create function public.journey_start(
  p_id uuid, p_truck text, p_co_driver text, p_previous_id uuid, p_odometer integer, p_fuel numeric
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  v_driver text := public.journey_driver_name();
  v_previous record;
  v_journey public.journey_sheets;
begin
  if v_driver is null then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('journey:' || p_truck, 0));

  select * into v_journey from public.journey_sheets where id = p_id and driver_id = auth.uid();
  if found then return v_journey; end if;
  if exists (select from public.journey_sheets where driver_id = auth.uid() and ended_at is null) then
    raise exception 'journey_driver_open';
  end if;

  select * into v_previous from public.journey_read_handover(p_truck);
  if v_previous.previous_journey_id is distinct from p_previous_id then
    raise exception 'journey_handover_changed';
  end if;
  insert into public.journey_sheets (
    id, driver_name, co_driver_name, truck_number, previous_journey_id, start_odometer, start_fuel
  ) values (
    p_id, v_driver, nullif(btrim(p_co_driver), ''), p_truck, p_previous_id,
    coalesce(v_previous.start_odometer, p_odometer), coalesce(v_previous.start_fuel, p_fuel)
  )
  returning * into v_journey;
  return v_journey;
end;
$$;

create function public.journey_finish(p_id uuid, p_odometer integer, p_fuel numeric)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  v_journey public.journey_sheets;
begin
  if public.journey_driver_name() is null then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  select * into v_journey
    from public.journey_sheets where id = p_id and driver_id = auth.uid() for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if v_journey.ended_at is not null then return v_journey; end if;
  update public.journey_sheets set end_odometer = p_odometer, end_fuel = p_fuel, ended_at = clock_timestamp()
    where id = p_id returning * into v_journey;
  return v_journey;
end;
$$;

create function public.journey_add_expense(
  p_id uuid, p_journey_id uuid, p_type text, p_description text, p_payment text,
  p_liters numeric, p_amount numeric, p_currency text, p_country text
)
returns public.journey_expenses language plpgsql security definer set search_path = ''
as $$
declare
  v_journey public.journey_sheets;
  v_expense public.journey_expenses;
begin
  if public.journey_driver_name() is null then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  select * into v_journey
    from public.journey_sheets where id = p_journey_id and driver_id = auth.uid() for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  select * into v_expense from public.journey_expenses where id = p_id and journey_id = p_journey_id;
  if found then return v_expense; end if;
  if v_journey.ended_at is not null then raise exception 'journey_closed'; end if;
  insert into public.journey_expenses (
    id, journey_id, expense_type, description, payment_method, quantity_liters, amount, currency, country
  ) values (
    p_id, p_journey_id, p_type, nullif(btrim(p_description), ''), p_payment, p_liters, p_amount, p_currency, p_country
  )
  returning * into v_expense;
  return v_expense;
end;
$$;

revoke all on function public.journey_driver_name() from public, anon, authenticated;
revoke all on function public.journey_read_handover(text) from public, anon, authenticated;
revoke all on function public.journey_start(uuid, text, text, uuid, integer, numeric) from public, anon, authenticated;
revoke all on function public.journey_finish(uuid, integer, numeric) from public, anon, authenticated;
revoke all on function public.journey_add_expense(uuid, uuid, text, text, text, numeric, numeric, text, text) from public, anon, authenticated;
grant execute on function public.journey_driver_name() to authenticated;
grant execute on function public.journey_read_handover(text) to authenticated;
grant execute on function public.journey_start(uuid, text, text, uuid, integer, numeric) to authenticated;
grant execute on function public.journey_finish(uuid, integer, numeric) to authenticated;
grant execute on function public.journey_add_expense(uuid, uuid, text, text, text, numeric, numeric, text, text) to authenticated;

commit;
