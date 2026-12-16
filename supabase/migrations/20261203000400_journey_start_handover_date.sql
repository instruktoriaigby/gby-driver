begin;

-- A regular handover follows the actual previous end. Sundays apply to the first journey.

create or replace function public.journey_start_v3(
  p_id uuid, p_truck text, p_co_driver text, p_previous_id uuid, p_odometer integer,
  p_mode text, p_brand text, p_left numeric, p_right numeric, p_start_date date, p_basis text
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  previous public.journey_sheets;
  previous_end_date date;
begin
  if public.journey_driver_name() is null or not exists (
    select from public.profiles p where p.id = auth.uid()
      and (p.role::text = 'admin'
        or (p.role::text in ('driver', 'master_driver') and p_mode = 'car_transporter')
        or (p.role::text in ('truck_driver', 'truck_master_driver') and p_mode = 'truck'))
  ) then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  perform pg_advisory_xact_lock(hashtextextended('journey:' || p_truck, 0));
  select * into j from public.journey_sheets where id = p_id and driver_id = auth.uid();
  if found then return j; end if;

  if p_start_date is null or not isfinite(p_start_date) or p_basis is null
    or p_basis not in ('regular', 'base_departure', 'new_truck') then
    raise exception 'journey_invalid_start_date';
  end if;
  if p_basis = 'new_truck' and (
    p_odometer is null or p_odometer not between 0 and 1000
    or exists (select from public.journey_sheets where truck_number = p_truck)
  ) then raise exception 'journey_start_not_new_truck'; end if;

  select earlier.* into previous from public.journey_read_handover(p_truck) h
  join public.journey_sheets earlier on earlier.id = h.previous_journey_id for share of earlier;
  if previous.id is distinct from p_previous_id then raise exception 'journey_handover_changed'; end if;
  previous_end_date := (previous.ended_at at time zone 'Europe/Vilnius')::date;
  if p_basis = 'regular' and previous_end_date is null and extract(isodow from p_start_date) <> 7 then
    raise exception 'journey_start_sunday_required';
  end if;
  if p_start_date < previous_end_date
    or (p_basis = 'regular' and previous_end_date is not null and p_start_date <> previous_end_date) then
    raise exception 'journey_start_handover_date';
  end if;

  j := public.journey_start_v2(p_id, p_truck, p_co_driver, p_previous_id, p_odometer, p_mode, p_brand, p_left, p_right);
  update public.journey_sheets
  set started_at = case when p_start_date = previous_end_date then previous.ended_at
        else p_start_date::timestamp at time zone 'Europe/Vilnius' end,
      start_requested_date = p_start_date, start_basis = p_basis,
      start_date_status = case when p_basis = 'regular' then 'confirmed' else 'pending' end
  where id = j.id returning * into j;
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
    end if;
  elsif p_action = 'correct' then
    final_date := p_date;
    final_status := 'corrected';
  else raise exception 'journey_invalid_start_date';
  end if;

  if j.start_date_status = 'pending' and j.start_basis = 'new_truck' and p_action in ('approve', 'correct')
    and (j.start_odometer not between 0 and 1000 or exists (
      select from public.journey_sheets other where other.truck_number = j.truck_number and other.id <> j.id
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
