begin;

alter table public.journey_sheets
  add column fuel_purchased_override numeric(12,3)
    check (fuel_purchased_override between 0 and 999999999.999);

create function public.journey_admin_update_with_fuel(
  p_id uuid, p_expected jsonb, p_changes jsonb, p_progress jsonb default null
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  journey public.journey_sheets;
  override_value numeric;
  other_changes jsonb;
begin
  if jsonb_typeof(p_expected) is distinct from 'object' or not (p_expected ? 'fuel_purchased_override')
    or jsonb_typeof(p_changes) is distinct from 'object' or not (p_changes ? 'fuel_purchased_override')
    or jsonb_typeof(p_changes->'fuel_purchased_override') not in ('number', 'null') then
    raise exception 'journey_invalid_edit';
  end if;
  override_value := (p_changes->>'fuel_purchased_override')::numeric;
  if override_value not between 0 and 999999999.999 or override_value <> round(override_value, 3) then
    raise exception 'journey_invalid_edit';
  end if;

  other_changes := p_changes - 'fuel_purchased_override';
  if p_progress is not null then
    journey := public.journey_admin_update(p_id, p_expected, other_changes, p_progress);
  elsif other_changes <> '{}'::jsonb then
    journey := public.journey_admin_update(p_id, p_expected, other_changes);
  else
    select j.* into journey from public.journey_sheets j
    where j.id = p_id and public.journey_report_editable(j) for update;
    if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
    if not (to_jsonb(journey) @> p_expected) then raise exception 'journey_edit_conflict'; end if;
  end if;

  update public.journey_sheets set fuel_purchased_override = override_value
  where id = journey.id returning * into journey;
  return journey;
end;
$$;

revoke all on function public.journey_admin_update_with_fuel(uuid, jsonb, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.journey_admin_update_with_fuel(uuid, jsonb, jsonb, jsonb) to authenticated;

notify pgrst, 'reload schema';
commit;
