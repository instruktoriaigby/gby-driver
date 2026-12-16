begin;

create or replace function public.journey_finish_report(
  p_id uuid, p_odometer integer, p_mode text, p_brand text, p_left numeric, p_right numeric,
  p_board_l100 numeric, p_eco_score numeric
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
begin
  perform public.journey_check_fleet(p_mode, p_brand);
  select * into j from public.journey_sheets where id = p_id and driver_id = auth.uid() for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if j.ended_at is not null then return j; end if;

  j := public.journey_finish_v2(p_id, p_odometer, p_mode, p_brand, p_left, p_right);
  if public.journey_report_editable(j) then
    update public.journey_sheets
    set report_board_l100 = p_board_l100, report_eco_score = p_eco_score
    where id = p_id returning * into j;
  end if;
  return j;
end;
$$;

notify pgrst, 'reload schema';
commit;
