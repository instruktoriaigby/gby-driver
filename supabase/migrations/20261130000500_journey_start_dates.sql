begin;

alter table public.journey_sheets
  add column start_basis text check (start_basis in ('regular', 'base_departure', 'new_truck')),
  add column start_requested_date date,
  add column start_date_status text check (start_date_status in ('confirmed', 'pending', 'approved', 'rejected', 'corrected')),
  add column start_date_reviewed_by uuid,
  add column start_date_reviewed_at timestamptz,
  add constraint journey_start_date_has_basis check (
    start_basis is null or (start_requested_date is not null and start_date_status is not null)
  ),
  add constraint journey_start_date_can_close check (
    ended_at is null or start_date_status is null or (start_date_status <> 'pending' and ended_at >= started_at)
  );

create function public.journey_can_review_start_date(p_mode text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select public.journey_is_admin() or exists (
    select from public.profiles p
    where p.id = auth.uid() and p.is_active is distinct from false
      and ((p.role::text = 'instructor' and p_mode = 'car_transporter')
        or (p.role::text = 'truck_instructor' and p_mode = 'truck'))
  )
$$;

create function public.journey_read_start_context(p_truck text)
returns table (
  previous_journey_id uuid, start_odometer integer, transport_mode text, truck_brand text,
  start_left_reading numeric, start_right_reading numeric, previous_end_date date
)
language sql stable security definer set search_path = ''
as $$
  select h.*, (j.ended_at at time zone 'Europe/Vilnius')::date
  from public.journey_read_handover_v2(p_truck) h
  join public.journey_sheets j on j.id = h.previous_journey_id
$$;

create function public.journey_start_v3(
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
  if p_basis = 'regular' and extract(isodow from p_start_date) <> 7 then
    raise exception 'journey_start_sunday_required';
  end if;
  if p_basis = 'new_truck' and (
    p_odometer is null or p_odometer not between 0 and 1000
    or exists (select from public.journey_sheets where truck_number = p_truck)
  ) then raise exception 'journey_start_not_new_truck'; end if;

  select earlier.* into previous from public.journey_read_handover(p_truck) h
  join public.journey_sheets earlier on earlier.id = h.previous_journey_id for share of earlier;
  if previous.id is distinct from p_previous_id then raise exception 'journey_handover_changed'; end if;
  previous_end_date := (previous.ended_at at time zone 'Europe/Vilnius')::date;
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

create function public.journey_pending_start_dates()
returns table (id uuid, truck_number text, driver_name text, transport_mode text, start_basis text,
  start_requested_date date, started_at timestamptz, start_odometer integer, start_date_status text)
language sql stable security definer set search_path = ''
as $$
  select j.id, j.truck_number, j.driver_name, j.transport_mode, j.start_basis, j.start_requested_date,
    j.started_at, j.start_odometer, j.start_date_status
  from public.journey_sheets j
  where j.start_date_status = 'pending' and public.journey_can_review_start_date(j.transport_mode)
  order by j.start_requested_date, j.id
$$;

create function public.journey_decide_start_date(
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
      final_date := previous_end_date + ((7 - extract(isodow from previous_end_date)::integer) % 7);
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

revoke all on function public.journey_can_review_start_date(text), public.journey_read_start_context(text),
  public.journey_start_v3(uuid, text, text, uuid, integer, text, text, numeric, numeric, date, text),
  public.journey_pending_start_dates(), public.journey_decide_start_date(uuid, timestamptz, text, text, date)
  from public, anon, authenticated;
grant execute on function public.journey_read_start_context(text),
  public.journey_start_v3(uuid, text, text, uuid, integer, text, text, numeric, numeric, date, text),
  public.journey_pending_start_dates(), public.journey_decide_start_date(uuid, timestamptz, text, text, date)
  to authenticated;

revoke execute on function public.journey_start(uuid, text, text, uuid, integer, numeric),
  public.journey_start_v2(uuid, text, text, uuid, integer, text, text, numeric, numeric)
  from public, anon, authenticated;

notify pgrst, 'reload schema';
commit;
