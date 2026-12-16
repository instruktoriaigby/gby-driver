begin;

alter table public.journey_sheets
  drop constraint journey_start_date_can_close,
  add constraint journey_start_date_can_close check (
    ended_at is null or start_date_status is null or ended_at >= started_at
  );

create or replace function public.journey_close_report(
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
  if clock_timestamp() < j.started_at then raise exception 'journey_report_cannot_close'; end if;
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

create or replace function public.journey_decide_start_date(
  p_id uuid, p_expected timestamptz, p_expected_status text, p_action text, p_date date
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  current_truck text;
  previous_end timestamptz;
  previous_end_date date;
  final_date date;
  final_time timestamptz;
  final_status text;
  sunday_offset integer;
begin
  select candidate.truck_number into current_truck from public.journey_sheets candidate
  where candidate.id = p_id and public.journey_can_review_start_date(public.journey_approval_mode(candidate));
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('journey:' || current_truck, 0));
  select * into j from public.journey_sheets where id = p_id for update;
  if not found or not public.journey_can_review_start_date(public.journey_approval_mode(j)) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if j.truck_number <> current_truck or j.started_at is distinct from p_expected
    or j.start_date_status is distinct from p_expected_status
    or (p_action in ('approve', 'reject') and j.start_date_status is distinct from 'pending') then
    raise exception 'journey_edit_conflict';
  end if;
  select ended_at into previous_end from public.journey_sheets where id = j.previous_journey_id for share;
  previous_end_date := (previous_end at time zone 'Europe/Vilnius')::date;
  if p_action = 'approve' then
    final_date := j.start_requested_date;
    final_status := 'approved';
  elsif p_action = 'reject' then
    final_status := 'rejected';
    if previous_end_date is not null then
      final_date := previous_end_date;
    else
      sunday_offset := extract(isodow from j.start_requested_date)::integer % 7;
      final_date := j.start_requested_date + case when sunday_offset <= 3 then -sunday_offset else 7 - sunday_offset end;
      if final_date > (j.ended_at at time zone 'Europe/Vilnius')::date then
        final_date := final_date - 7;
      end if;
    end if;
  elsif p_action = 'correct' then
    final_date := p_date;
    final_status := 'corrected';
  else raise exception 'journey_invalid_start_date';
  end if;

  if j.start_date_status = 'pending' and j.start_basis = 'new_truck' and p_action in ('approve', 'correct')
    and (j.start_odometer not between 0 and 1000 or j.previous_journey_id is not null or exists (
      select from public.journey_sheets other
      where other.truck_number = j.truck_number and other.id <> j.id and other.started_at < j.started_at
    )) then raise exception 'journey_start_not_new_truck'; end if;
  if final_date is null or not isfinite(final_date) or final_date < previous_end_date then
    raise exception 'journey_start_handover_date';
  end if;
  final_time := case when final_date = previous_end_date then previous_end
    when final_date = (j.started_at at time zone 'Europe/Vilnius')::date then j.started_at
    else final_date::timestamp at time zone 'Europe/Vilnius' end;
  if final_time < previous_end or final_time > j.ended_at then
    raise exception 'journey_start_handover_date';
  end if;
  update public.journey_sheets set started_at = final_time, start_date_status = final_status,
    start_date_reviewed_by = auth.uid(), start_date_reviewed_at = clock_timestamp()
  where id = p_id;
end;
$$;

notify pgrst, 'reload schema';
commit;
