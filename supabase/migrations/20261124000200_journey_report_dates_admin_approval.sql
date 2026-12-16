begin;

create index journey_sheets_closed_date on public.journey_sheets (ended_at desc, id desc)
  where ended_at is not null;

create function public.journey_report_rows(p_kind text, p_closed_from date, p_closed_to date)
returns table (journey jsonb, fuel_purchased numeric, cutoff_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_admin boolean;
  v_from timestamptz;
  v_until timestamptz;
begin
  if public.journey_driver_name() is null then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if p_kind is null or p_kind not in ('completed', 'interim') then
    raise exception 'journey_invalid_report';
  end if;
  if p_kind = 'completed' then
    if not isfinite(p_closed_from) or not isfinite(p_closed_to) or p_closed_from > p_closed_to then
      raise exception 'journey_invalid_report_dates';
    end if;
    v_from := p_closed_from::timestamp at time zone 'Europe/Vilnius';
    v_until := (p_closed_to + 1)::timestamp at time zone 'Europe/Vilnius';
  end if;
  v_admin := public.journey_is_admin();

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
      and (
        (p_kind = 'completed' and j.ended_at is not null
          and (v_from is null or j.ended_at >= v_from)
          and (v_until is null or j.ended_at < v_until))
        or (p_kind = 'interim' and j.ended_at is null)
      )
    order by case when p_kind = 'completed' then j.ended_at else j.started_at end desc, j.id desc;
end;
$$;

revoke all on function public.journey_report_rows(text, date, date) from public, anon, authenticated;
grant execute on function public.journey_report_rows(text, date, date) to authenticated;

create or replace function public.journey_report_rows(p_kind text)
returns table (journey jsonb, fuel_purchased numeric, cutoff_at timestamptz)
language sql stable security definer set search_path = ''
as $$
  select * from public.journey_report_rows(p_kind, null::date, null::date)
$$;

create or replace function public.journey_expense_approval_modes()
returns text[] language sql stable security definer set search_path = ''
as $$
  select case when public.journey_is_admin() then array['car_transporter', 'truck']
  else array(
    select case p.role::text when 'instructor' then 'car_transporter' when 'truck_instructor' then 'truck' end
    from public.profiles p where p.id = auth.uid() and p.is_active is distinct from false
      and p.role::text in ('instructor', 'truck_instructor')
    union
    select m.transport_mode::text
    from public.journey_manager_approvers a
    join public.managers m on m.id::text = a.manager_id
    join public.profiles p on p.id = a.user_id
    where a.user_id = auth.uid() and p.is_active is distinct from false and m.is_active is distinct from false
      and m.transport_mode::text in ('car_transporter', 'truck')
  ) end
$$;

notify pgrst, 'reload schema';
commit;
