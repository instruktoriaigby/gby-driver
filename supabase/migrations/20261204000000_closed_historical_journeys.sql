begin;

alter table public.journey_sheets
  add column if not exists historical_source_row integer,
  alter column driver_id drop not null,
  alter column start_odometer drop not null,
  alter column start_fuel drop not null,
  drop constraint if exists journey_sheets_check1,
  drop constraint if exists journey_sheets_fleet_brand,
  drop constraint if exists journey_sheets_required_readings,
  drop constraint if exists journey_sheets_historical_closed;

alter table public.journey_sheets
  add constraint journey_sheets_historical_closed check (
    historical_source_row is null or (
      historical_source_row > 0 and ended_at is not null and ended_at >= started_at
      and transport_mode is not null and transport_mode in ('truck', 'car_transporter')
    )
  ),
  add constraint journey_sheets_required_readings check (
    historical_source_row is not null or (
      driver_id is not null and start_odometer is not null and start_fuel is not null
      and (
        (ended_at is null and end_odometer is null and end_fuel is null)
        or (ended_at is not null and end_odometer is not null and end_fuel is not null)
      )
    )
  ),
  add constraint journey_sheets_fleet_brand check (
    (transport_mode is null and truck_brand is null)
    or (historical_source_row is not null and truck_brand is null)
    or (transport_mode is not null and truck_brand is not null and (
      (transport_mode = 'truck' and truck_brand in ('mercedes_benz', 'man'))
      or (transport_mode = 'car_transporter' and truck_brand in ('mercedes_benz', 'scania', 'volvo', 'renault'))
    ))
  );

create or replace function public.journey_sync_drivers()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if new.driver_id is not null then
      insert into public.journey_drivers (journey_id, driver_id, driver_name, active)
      values (new.id, new.driver_id, new.driver_name, new.ended_at is null);
    end if;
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

notify pgrst, 'reload schema';
commit;
