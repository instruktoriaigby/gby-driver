begin;

create or replace function public.journey_save_incident_counts(
  p_id uuid, p_fuel_theft_count integer, p_traffic_accident_count integer, p_cargo_defect_count integer,
  p_expected jsonb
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

  select target.* into j from public.journey_sheets target
  where target.id = p_id and public.journey_report_editable(target) for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  if (j.fuel_theft_count, j.traffic_accident_count, j.cargo_defect_count)
    = (p_fuel_theft_count, p_traffic_accident_count, p_cargo_defect_count) then
    return;
  end if;
  if p_expected is distinct from jsonb_build_object(
    'fuel_theft_count', j.fuel_theft_count,
    'traffic_accident_count', j.traffic_accident_count,
    'cargo_defect_count', j.cargo_defect_count
  ) then
    raise exception 'journey_edit_conflict';
  end if;

  update public.journey_sheets
  set fuel_theft_count = p_fuel_theft_count,
      traffic_accident_count = p_traffic_accident_count,
      cargo_defect_count = p_cargo_defect_count
  where id = p_id;
end;
$$;

notify pgrst, 'reload schema';
commit;
