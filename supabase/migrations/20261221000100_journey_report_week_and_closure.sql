begin;

-- Keep unknown legacy closure times null, including historical imports.
alter table public.journey_sheets add column closed_at timestamptz;

create function public.journey_stamp_closure() returns trigger
language plpgsql set search_path = ''
as $$
begin
  if new.ended_at is null then
    new.closed_at := null;
  elsif old.ended_at is null then
    new.closed_at := clock_timestamp();
  else
    new.closed_at := old.closed_at;
  end if;
  return new;
end;
$$;
create trigger journey_stamp_closure before update of ended_at on public.journey_sheets
for each row execute function public.journey_stamp_closure();

-- Same measured-fuel checks as journey_finish_measured, with manager-only date selection.
create function public.journey_finish_report_at(
  p_id uuid, p_odometer integer, p_mode text, p_brand text, p_left numeric, p_right numeric, p_total numeric,
  p_board_l100 numeric, p_eco_score numeric, p_end_local timestamp
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  j public.journey_sheets;
  left_liters numeric;
  right_liters numeric;
  end_time timestamptz := p_end_local at time zone 'Europe/Vilnius';
begin
  select * into j from public.journey_sheets where id = p_id for update;
  if j.id is null or public.journey_report_editable(j) is not true then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if j.ended_at is not null then return j; end if;
  if end_time is null or not isfinite(end_time) or end_time < j.started_at
    or (end_time at time zone 'Europe/Vilnius') <> p_end_local
    or clock_timestamp() < j.started_at or p_odometer is null or p_odometer < j.start_odometer then
    raise exception 'journey_report_cannot_close';
  end if;
  if p_mode is distinct from public.journey_approval_mode(j)
    or (j.truck_brand is not null and p_brand is distinct from j.truck_brand) then
    raise exception 'journey_invalid_fleet';
  end if;
  perform public.journey_check_report_fleet(p_mode, p_brand);
  if p_total is null then
    left_liters := public.journey_tank_liters(p_mode, p_brand, 'left', p_left);
    right_liters := public.journey_tank_liters(p_mode, p_brand, 'right', p_right);
  elsif p_left is not null or p_right is not null or p_total not between 0 and 9999999.999 or p_total <> round(p_total, 3) then
    raise exception 'journey_invalid_fuel';
  end if;
  update public.journey_sheets
  set transport_mode = p_mode, truck_brand = p_brand, end_odometer = p_odometer, ended_at = end_time,
    end_left_reading = p_left, end_right_reading = p_right, end_left_liters = left_liters, end_right_liters = right_liters,
    end_fuel = coalesce(p_total, left_liters + right_liters), end_fuel_calculated = false,
    report_board_l100 = coalesce(p_board_l100, report_board_l100),
    report_eco_score = coalesce(p_eco_score, report_eco_score)
  where id = p_id returning * into j;
  return j;
end;
$$;

revoke all on function public.journey_finish_report_at(uuid, integer, text, text, numeric, numeric, numeric, numeric, numeric, timestamp) from public, anon;
grant execute on function public.journey_finish_report_at(uuid, integer, text, text, numeric, numeric, numeric, numeric, numeric, timestamp) to authenticated;

do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_create_report(uuid,text,uuid,integer,text,text,numeric,numeric,date,uuid[])'::regprocedure
  );
  anchor constant text := 'if p_start_date is null or not isfinite(p_start_date)';
begin
  if strpos(definition, anchor) = 0 then raise exception 'journey_start_source_not_found'; end if;
  execute replace(definition, anchor, $sql$if extract(isodow from p_start_date) <> 7 then
    raise exception 'journey_start_sunday_required';
  end if;
  $sql$ || anchor);
end;
$$;

-- Preserve existing visibility and search filters. Both directions use descending IDs for ties.
do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_history_page(jsonb,jsonb,integer,timestamptz,uuid,uuid[],boolean)'::regprocedure
  );
  old_cursor constant text := $sql$(
    p_before_id is null
    or (j.ended_at, j.id) < (p_before_at, p_before_id)
    or (j.ended_at is null and (p_before_at is not null or j.id < p_before_id))
  )$sql$;
  old_order constant text := 'order by j.ended_at desc nulls last, j.id desc';
begin
  if strpos(definition, old_cursor) = 0 or strpos(definition, old_order) = 0 then
    raise exception 'apply_journey_history_end_order_first';
  end if;
  definition := replace(definition, 'where ' || old_cursor, $sql$cross join lateral (
    select case when p_filters->>'sort' in ('closed_at','closed_asc') then j.closed_at else j.ended_at end as stamp,
      coalesce(p_filters->>'sort' = 'closed_asc', false) as oldest_first
  ) sorting
  where (
    p_before_id is null
    or (sorting.stamp is null and p_before_at is not null)
    or (sorting.stamp is not distinct from p_before_at and j.id < p_before_id)
    or case when sorting.oldest_first then sorting.stamp > p_before_at else sorting.stamp < p_before_at end
  )$sql$);
  execute replace(definition, old_order, $sql$order by
    case when sorting.oldest_first then sorting.stamp end asc nulls last,
    case when not sorting.oldest_first then sorting.stamp end desc nulls last,
    j.id desc$sql$);
end;
$$;

notify pgrst, 'reload schema';
commit;
