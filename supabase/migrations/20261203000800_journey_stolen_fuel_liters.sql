begin;

alter table public.journey_sheets
  add column fuel_stolen_liters numeric(10,3),
  add constraint journey_stolen_fuel_liters_valid check (
    fuel_stolen_liters is null
    or (fuel_theft_count > 0 and fuel_stolen_liters between 0.001 and 9999999.999)
  );

drop function public.journey_save_incident_counts(uuid, integer, integer, integer, jsonb);

create function public.journey_save_incident_counts(
  p_id uuid, p_fuel_theft_count integer, p_traffic_accident_count integer, p_cargo_defect_count integer,
  p_fuel_stolen_liters numeric, p_expected jsonb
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
  if (p_fuel_theft_count = 0 and p_fuel_stolen_liters is not null)
    or (p_fuel_theft_count > 0 and (p_fuel_stolen_liters is null
      or p_fuel_stolen_liters not between 0.001 and 9999999.999
      or p_fuel_stolen_liters <> round(p_fuel_stolen_liters, 3))) then
    raise exception 'journey_invalid_stolen_fuel_liters';
  end if;

  select target.* into j from public.journey_sheets target
  where target.id = p_id and public.journey_report_editable(target) for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  if (j.fuel_theft_count, j.traffic_accident_count, j.cargo_defect_count, j.fuel_stolen_liters)
    is not distinct from (p_fuel_theft_count, p_traffic_accident_count, p_cargo_defect_count, p_fuel_stolen_liters) then
    return;
  end if;
  if p_expected is distinct from jsonb_build_object(
    'fuel_theft_count', j.fuel_theft_count,
    'traffic_accident_count', j.traffic_accident_count,
    'cargo_defect_count', j.cargo_defect_count,
    'fuel_stolen_liters', j.fuel_stolen_liters
  ) then
    raise exception 'journey_edit_conflict';
  end if;

  update public.journey_sheets
  set fuel_theft_count = p_fuel_theft_count,
      traffic_accident_count = p_traffic_accident_count,
      cargo_defect_count = p_cargo_defect_count,
      fuel_stolen_liters = p_fuel_stolen_liters
  where id = p_id;
end;
$$;

revoke all on function public.journey_save_incident_counts(uuid, integer, integer, integer, numeric, jsonb)
  from public, anon, authenticated;
grant execute on function public.journey_save_incident_counts(uuid, integer, integer, integer, numeric, jsonb)
  to authenticated;

notify pgrst, 'reload schema';
commit;
