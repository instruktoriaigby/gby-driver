begin;

create or replace function public.journey_driver_rating(p_month date, p_mode text, p_page integer)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  report_modes text[] := public.journey_report_modes();
  driver_mode text;
begin
  if cardinality(report_modes) = 0 then
    select case p.role::text
      when 'driver' then 'car_transporter'
      when 'master_driver' then 'car_transporter'
      when 'truck_driver' then 'truck'
      when 'truck_master_driver' then 'truck'
    end into driver_mode
    from public.profiles p
    where p.id = auth.uid() and p.is_active is distinct from false;

    if driver_mode is not null then
      if p_month < date '2026-10-01' then
        return jsonb_build_object('score', null);
      end if;
      return jsonb_build_object('score', null)
        || public.journey_driver_rating_data(p_month, driver_mode, p_page, array[auth.uid()::text]);
    end if;
  end if;

  if p_mode is null or not (p_mode = any (report_modes)) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  return public.journey_driver_rating_data(p_month, p_mode, p_page, null);
end;
$$;

notify pgrst, 'reload schema';
commit;
