begin;

alter table public.journey_expenses
  add column approved_at timestamptz,
  add column approved_by uuid,
  add column approved_by_name text,
  add constraint journey_expense_approval_check check (
    num_nonnulls(approved_at, approved_by, approved_by_name) = 0
    or (payment_method = 'personal' and num_nonnulls(approved_at, approved_by, approved_by_name) = 3)
  );

create index journey_expenses_pending_approval on public.journey_expenses (recorded_at, id)
  where payment_method = 'personal' and approved_at is null;

create table public.journey_manager_approvers (
  manager_id text primary key,
  user_id uuid not null references auth.users(id) on delete cascade
);
create index journey_manager_approvers_user on public.journey_manager_approvers (user_id);
alter table public.journey_manager_approvers enable row level security;
revoke all on public.journey_manager_approvers from public, anon, authenticated;

create function public.journey_set_manager_account(p_manager_id text, p_email text)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  account uuid;
begin
  if not public.journey_is_admin() then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if not exists (select from public.managers where id::text = p_manager_id) then
    raise exception 'journey_manager_missing';
  end if;
  if nullif(btrim(p_email), '') is null then
    delete from public.journey_manager_approvers where manager_id = p_manager_id;
    return;
  end if;

  select u.id into account
  from auth.users u join public.profiles p on p.id = u.id
  where lower(u.email) = lower(btrim(p_email)) and p.is_active is distinct from false;
  if account is null then raise exception 'journey_manager_account_missing'; end if;

  insert into public.journey_manager_approvers (manager_id, user_id) values (p_manager_id, account)
  on conflict (manager_id) do update set user_id = excluded.user_id;
end;
$$;

create function public.journey_manager_accounts()
returns table (manager_id text, email text)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.journey_is_admin() then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  return query
    select a.manager_id, u.email::text from public.journey_manager_approvers a
    join auth.users u on u.id = a.user_id
    join public.managers m on m.id::text = a.manager_id;
end;
$$;

create function public.journey_expense_approval_modes()
returns text[] language sql stable security definer set search_path = ''
as $$
  select array(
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
  )
$$;

create function public.journey_approval_mode(j public.journey_sheets)
returns text language sql stable set search_path = ''
as $$
  select coalesce(j.transport_mode, (
    select case
      when p.role::text in ('truck_driver', 'truck_master_driver') then 'truck'
      when p.role::text in ('driver', 'master_driver') then 'car_transporter'
      when p.transport_mode::text in ('truck', 'car_transporter') then p.transport_mode::text
    end
    from public.profiles p where p.id = j.driver_id
  ), 'car_transporter')
$$;

create function public.journey_pending_expenses()
returns table (expense jsonb, truck_number text, driver_name text, transport_mode text)
language sql stable security definer set search_path = ''
as $$
  select to_jsonb(e), j.truck_number, j.driver_name, public.journey_approval_mode(j)
  from public.journey_expenses e
  join public.journey_sheets j on j.id = e.journey_id
  where e.payment_method = 'personal' and e.approved_at is null
    and j.driver_id <> auth.uid()
    and public.journey_approval_mode(j) = any ((select public.journey_expense_approval_modes())::text[])
  order by e.recorded_at, e.id
$$;

create function public.journey_approve_expense(p_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  actor uuid := auth.uid();
  modes text[] := public.journey_expense_approval_modes();
  approver_name text;
begin
  if cardinality(modes) = 0 then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  -- The journey may be reassigned between parks by an administrator.
  perform 1 from public.journey_expenses e join public.journey_sheets j on j.id = e.journey_id
  where e.id = p_id and e.payment_method = 'personal'
    and j.driver_id <> actor and public.journey_approval_mode(j) = any (modes)
  for share of j;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  select coalesce(nullif(btrim(p.full_name), ''), nullif(auth.jwt()->>'email', ''), actor::text)
  into approver_name from public.profiles p where p.id = actor;

  update public.journey_expenses
  set approved_at = clock_timestamp(), approved_by = actor, approved_by_name = approver_name
  where id = p_id and approved_at is null;
end;
$$;

revoke all on function public.journey_set_manager_account(text, text), public.journey_manager_accounts(),
  public.journey_expense_approval_modes(), public.journey_approval_mode(public.journey_sheets),
  public.journey_pending_expenses(), public.journey_approve_expense(uuid) from public, anon, authenticated;
grant execute on function public.journey_set_manager_account(text, text), public.journey_manager_accounts(),
  public.journey_expense_approval_modes(), public.journey_pending_expenses(), public.journey_approve_expense(uuid)
  to authenticated;

notify pgrst, 'reload schema';
commit;
