begin;

alter table public.journey_expenses add column compensated_amount numeric(12,2);

update public.journey_expenses
set compensated_amount = amount
where approval_decision = 'compensate';

alter table public.journey_expenses
  add constraint journey_expense_compensated_amount_check check (
    (approval_decision is not distinct from 'compensate'
      and compensated_amount is not null and compensated_amount between 0.01 and amount)
    or (approval_decision is distinct from 'compensate' and compensated_amount is null)
  );

create function public.journey_resolved_expenses()
returns table (expense jsonb, truck_number text, driver_name text, transport_mode text)
language sql stable security definer set search_path = ''
as $$
  select to_jsonb(e), j.truck_number, j.driver_name, public.journey_approval_mode(j)
  from public.journey_expenses e
  join public.journey_sheets j on j.id = e.journey_id
  where (e.payment_method = 'personal' or e.expense_type = 'fine') and e.approved_at is not null
    and j.driver_id <> auth.uid()
    and public.journey_approval_mode(j) = any ((select public.journey_expense_approval_modes())::text[])
  order by e.approved_at desc, e.id desc
$$;

create function public.journey_decide_expense(
  p_id uuid, p_decision text, p_amount numeric, p_expected_approved_at timestamptz
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  modes text[] := public.journey_expense_approval_modes();
  expense public.journey_expenses;
  approved_amount numeric;
  approver_name text;
begin
  if p_decision is null or p_decision not in ('compensate', 'do_not_compensate') then
    raise exception 'journey_invalid_expense_decision';
  end if;
  if cardinality(modes) = 0 then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  select e.* into expense
  from public.journey_expenses e join public.journey_sheets j on j.id = e.journey_id
  where e.id = p_id and (e.payment_method = 'personal' or e.expense_type = 'fine')
    and j.driver_id <> actor and public.journey_approval_mode(j) = any (modes)
  for share of j for update of e;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  if p_decision = 'compensate' then
    approved_amount := coalesce(p_amount, expense.amount);
    if approved_amount not between 0.01 and expense.amount or approved_amount <> round(approved_amount, 2) then
      raise exception 'journey_invalid_compensation_amount';
    end if;
  elsif p_amount is not null then
    raise exception 'journey_invalid_compensation_amount';
  end if;

  if expense.approval_decision = p_decision and expense.compensated_amount is not distinct from approved_amount then
    return;
  end if;
  if expense.approved_at is distinct from p_expected_approved_at then
    raise exception 'journey_expense_already_decided';
  end if;

  select coalesce(nullif(btrim(p.full_name), ''), nullif(auth.jwt()->>'email', ''), actor::text)
  into approver_name from public.profiles p where p.id = actor;
  update public.journey_expenses
  set approved_at = clock_timestamp(), approved_by = actor, approved_by_name = approver_name,
      approval_decision = p_decision, compensated_amount = approved_amount
  where id = p_id;
end;
$$;

create or replace function public.journey_decide_expense(p_id uuid, p_decision text)
returns void language sql security definer set search_path = ''
as $$
  select public.journey_decide_expense(p_id, p_decision, null::numeric, null::timestamptz)
$$;

revoke all on function public.journey_resolved_expenses(),
  public.journey_decide_expense(uuid, text, numeric, timestamptz) from public, anon, authenticated;
grant execute on function public.journey_resolved_expenses(),
  public.journey_decide_expense(uuid, text, numeric, timestamptz) to authenticated;

notify pgrst, 'reload schema';
commit;
