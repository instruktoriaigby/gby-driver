begin;

create function public.journey_start_fuel_summary(
  p_truck text, p_mode text, p_brand text, p_previous_id uuid,
  p_left numeric, p_right numeric, p_managed boolean
)
returns table (left_liters numeric, right_liters numeric, total_liters numeric)
language plpgsql stable security definer set search_path = ''
as $$
declare
  previous_id uuid;
begin
  if p_managed then
    select h.previous_journey_id into previous_id
    from public.journey_report_handover(p_truck, p_mode) h;
  else
    select h.previous_journey_id into previous_id
    from public.journey_read_start_context(p_truck) h;
  end if;
  if previous_id is distinct from p_previous_id then
    raise exception 'journey_handover_changed';
  end if;

  if p_left is null and p_right is null then
    select j.end_left_liters, j.end_right_liters, j.end_fuel
      into left_liters, right_liters, total_liters
    from public.journey_sheets j where j.id = previous_id;
  else
    if p_managed then
      perform public.journey_check_report_fleet(p_mode, p_brand);
    else
      perform public.journey_check_fleet(p_mode, p_brand);
    end if;
    if p_left is not null then
      left_liters := public.journey_tank_liters(p_mode, p_brand, 'left', p_left);
    end if;
    if p_right is not null then
      right_liters := public.journey_tank_liters(p_mode, p_brand, 'right', p_right);
    end if;
    total_liters := left_liters + right_liters;
  end if;
  return next;
end;
$$;

revoke all on function public.journey_start_fuel_summary(text, text, text, uuid, numeric, numeric, boolean)
  from public, anon, authenticated;
grant execute on function public.journey_start_fuel_summary(text, text, text, uuid, numeric, numeric, boolean)
  to authenticated;

notify pgrst, 'reload schema';
commit;
