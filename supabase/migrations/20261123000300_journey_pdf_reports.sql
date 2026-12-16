begin;

alter table public.journey_sheets
  add column report_board_l100 numeric(7,2) check (report_board_l100 between 0 and 99999.99),
  add column report_eco_score numeric(7,2) check (report_eco_score between 0 and 99999.99),
  add column report_progress jsonb;

create function public.journey_finish_report(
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
  update public.journey_sheets set report_board_l100 = p_board_l100, report_eco_score = p_eco_score
    where id = p_id returning * into j;
  return j;
end;
$$;

create function public.journey_save_report_progress(
  p_id uuid, p_odometer integer, p_mode text, p_brand text, p_left numeric, p_right numeric,
  p_board_l100 numeric, p_eco_score numeric
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  v_left numeric;
  v_right numeric;
begin
  perform public.journey_check_fleet(p_mode, p_brand);
  select * into j from public.journey_sheets where id = p_id and driver_id = auth.uid() for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if j.ended_at is not null then raise exception 'journey_closed'; end if;
  if j.truck_brand is not null and (j.transport_mode <> p_mode or j.truck_brand <> p_brand) then
    raise exception 'journey_invalid_fleet';
  end if;
  if p_odometer is null or p_odometer < j.start_odometer
    or (p_board_l100 is not null and not (p_board_l100 between 0 and 99999.99))
    or (p_eco_score is not null and not (p_eco_score between 0 and 99999.99)) then
    raise exception 'journey_invalid_progress';
  end if;
  v_left := public.journey_tank_liters(p_mode, p_brand, 'left', p_left);
  v_right := public.journey_tank_liters(p_mode, p_brand, 'right', p_right);
  update public.journey_sheets set report_progress = jsonb_build_object(
    'measured_at', clock_timestamp(), 'odometer', p_odometer,
    'left_reading', p_left, 'right_reading', p_right,
    'fuel', v_left + v_right, 'left_liters', v_left, 'right_liters', v_right,
    'transport_mode', p_mode, 'truck_brand', p_brand,
    'board_l100', round(p_board_l100, 2), 'eco_score', round(p_eco_score, 2)
  ) where id = p_id returning * into j;
  return j;
end;
$$;

create function public.journey_report_rows(p_kind text)
returns table (journey jsonb, fuel_purchased numeric, cutoff_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_admin boolean;
begin
  if public.journey_driver_name() is null then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if p_kind is null or p_kind not in ('completed', 'interim') then
    raise exception 'journey_invalid_report';
  end if;
  select exists (select from public.profiles where id = auth.uid() and role = 'admin') into v_admin;
  return query
    select to_jsonb(j), coalesce(f.total, 0), snapshot.cutoff
    from public.journey_sheets j
    cross join lateral (
      select coalesce(j.ended_at, (j.report_progress->>'measured_at')::timestamptz, statement_timestamp()) as cutoff
    ) snapshot
    cross join lateral (
      select sum(e.quantity_liters) as total
      from public.journey_expenses e
      where e.journey_id = j.id and e.expense_type = 'fuel' and e.recorded_at <= snapshot.cutoff
    ) f
    where (v_admin or j.driver_id = auth.uid())
      and ((p_kind = 'completed' and j.ended_at is not null) or (p_kind = 'interim' and j.ended_at is null))
    order by j.started_at desc, j.id desc;
end;
$$;

revoke all on function public.journey_finish_report(uuid, integer, text, text, numeric, numeric, numeric, numeric) from public, anon, authenticated;
revoke all on function public.journey_save_report_progress(uuid, integer, text, text, numeric, numeric, numeric, numeric) from public, anon, authenticated;
revoke all on function public.journey_report_rows(text) from public, anon, authenticated;
grant execute on function public.journey_finish_report(uuid, integer, text, text, numeric, numeric, numeric, numeric) to authenticated;
grant execute on function public.journey_save_report_progress(uuid, integer, text, text, numeric, numeric, numeric, numeric) to authenticated;
grant execute on function public.journey_report_rows(text) to authenticated;

notify pgrst, 'reload schema';
commit;
