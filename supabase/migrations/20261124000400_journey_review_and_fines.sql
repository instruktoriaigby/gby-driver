begin;

alter table public.journey_expenses add column approval_decision text;
update public.journey_expenses set approval_decision = 'compensate' where approved_at is not null;

alter table public.journey_expenses
  drop constraint journey_expense_approval_check,
  add constraint journey_expense_approval_check check (
    num_nonnulls(approved_at, approved_by, approved_by_name, approval_decision) = 0
    or (
      (payment_method = 'personal' or expense_type = 'fine')
      and num_nonnulls(approved_at, approved_by, approved_by_name, approval_decision) = 4
      and approval_decision in ('compensate', 'do_not_compensate')
    )
  );

drop index public.journey_expenses_pending_approval;
create index journey_expenses_pending_approval on public.journey_expenses (recorded_at, id)
  where (payment_method = 'personal' or expense_type = 'fine') and approved_at is null;

create or replace function public.journey_pending_expenses()
returns table (expense jsonb, truck_number text, driver_name text, transport_mode text)
language sql stable security definer set search_path = ''
as $$
  select to_jsonb(e), j.truck_number, j.driver_name, public.journey_approval_mode(j)
  from public.journey_expenses e
  join public.journey_sheets j on j.id = e.journey_id
  where (e.payment_method = 'personal' or e.expense_type = 'fine') and e.approved_at is null
    and j.driver_id <> auth.uid()
    and public.journey_approval_mode(j) = any ((select public.journey_expense_approval_modes())::text[])
  order by e.recorded_at, e.id
$$;

create function public.journey_decide_expense(p_id uuid, p_decision text)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  modes text[] := public.journey_expense_approval_modes();
  previous_decision text;
  approver_name text;
begin
  if p_decision is null or p_decision not in ('compensate', 'do_not_compensate') then
    raise exception 'journey_invalid_expense_decision';
  end if;
  if cardinality(modes) = 0 then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  select e.approval_decision into previous_decision
  from public.journey_expenses e join public.journey_sheets j on j.id = e.journey_id
  where e.id = p_id and (e.payment_method = 'personal' or e.expense_type = 'fine')
    and j.driver_id <> actor and public.journey_approval_mode(j) = any (modes)
  for share of j for update of e;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if previous_decision is not null then
    if previous_decision = p_decision then return; end if;
    raise exception 'journey_expense_already_decided';
  end if;

  select coalesce(nullif(btrim(p.full_name), ''), nullif(auth.jwt()->>'email', ''), actor::text)
  into approver_name from public.profiles p where p.id = actor;
  update public.journey_expenses
  set approved_at = clock_timestamp(), approved_by = actor, approved_by_name = approver_name,
      approval_decision = p_decision
  where id = p_id;
end;
$$;

create or replace function public.journey_approve_expense(p_id uuid)
returns void language sql security definer set search_path = ''
as $$
  select public.journey_decide_expense(p_id, 'compensate')
$$;

create function public.journey_can_review_trip(p_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select from public.journey_sheets j
    where j.id = p_id
      and public.journey_approval_mode(j) = any ((select public.journey_expense_approval_modes())::text[])
  )
$$;

create policy journey_sheets_read_reviewer on public.journey_sheets for select to authenticated
  using ((select cardinality(public.journey_expense_approval_modes()) > 0) and public.journey_can_review_trip(id));

create function public.journey_fleet_review_trip(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.journey_can_review_trip(p_id) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  return (
    select jsonb_build_object('truck_number', truck_number, 'started_at', started_at, 'ended_at', ended_at)
    from public.journey_sheets where id = p_id
  );
end;
$$;

revoke all on function public.journey_decide_expense(uuid, text), public.journey_can_review_trip(uuid),
  public.journey_fleet_review_trip(uuid) from public, anon, authenticated;
grant execute on function public.journey_decide_expense(uuid, text), public.journey_can_review_trip(uuid),
  public.journey_fleet_review_trip(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
