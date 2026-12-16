begin;

create table public.journey_approval_contacts (
  driver_id uuid primary key references auth.users(id) on delete cascade,
  manager_id text references public.journey_manager_approvers(manager_id) on delete set null,
  instructor_id uuid references auth.users(id) on delete set null
);
alter table public.journey_approval_contacts enable row level security;
revoke all on public.journey_approval_contacts from public, anon, authenticated;

create function public.journey_contact_driver_mode(p_role text)
returns text language sql immutable set search_path = ''
as $$
  select case when p_role in ('driver', 'master_driver') then 'car_transporter'
    when p_role in ('truck_driver', 'truck_master_driver') then 'truck' end
$$;

create function public.journey_approval_contact_options(p_mode text)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.journey_is_admin() then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  return jsonb_build_object(
    'drivers', coalesce((
      select jsonb_agg(jsonb_build_object('id', p.id, 'name', coalesce(nullif(btrim(p.full_name), ''), u.email, p.id::text),
        'manager_id', c.manager_id, 'instructor_id', c.instructor_id) order by p.full_name, p.id)
      from public.profiles p join auth.users u on u.id = p.id
      left join public.journey_approval_contacts c on c.driver_id = p.id
      where public.journey_contact_driver_mode(p.role::text) = p_mode and p.is_active is distinct from false
    ), '[]'::jsonb),
    'managers', coalesce((
      select jsonb_agg(jsonb_build_object('id', a.manager_id, 'name', m.full_name) order by m.full_name, a.manager_id)
      from public.journey_manager_approvers a join public.managers m on m.id::text = a.manager_id
      join public.profiles p on p.id = a.user_id join auth.users u on u.id = a.user_id
      where m.transport_mode::text = p_mode and m.is_active is distinct from false
        and p.is_active is distinct from false and nullif(btrim(u.email), '') is not null
    ), '[]'::jsonb),
    'instructors', coalesce((
      select jsonb_agg(jsonb_build_object('id', p.id, 'name', coalesce(nullif(btrim(p.full_name), ''), u.email))
        order by p.full_name, p.id)
      from public.profiles p join auth.users u on u.id = p.id
      where p.role::text = case p_mode when 'car_transporter' then 'instructor' when 'truck' then 'truck_instructor' end
        and p.is_active is distinct from false and nullif(btrim(u.email), '') is not null
    ), '[]'::jsonb)
  );
end;
$$;

create function public.journey_set_approval_contacts(p_driver uuid, p_manager text, p_instructor uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  driver_mode text;
  options jsonb;
begin
  if not public.journey_is_admin() then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  select public.journey_contact_driver_mode(p.role::text) into driver_mode
  from public.profiles p where p.id = p_driver and p.is_active is distinct from false;
  if driver_mode is null then raise exception 'journey_invalid_approval_contacts'; end if;
  options := public.journey_approval_contact_options(driver_mode);
  if (p_manager is not null and not (options->'managers' @> jsonb_build_array(jsonb_build_object('id', p_manager))))
    or (p_instructor is not null and not (options->'instructors' @> jsonb_build_array(jsonb_build_object('id', p_instructor))))
    or p_instructor = p_driver then
    raise exception 'journey_invalid_approval_contacts';
  end if;
  if p_manager is not null and exists (
    select from public.journey_manager_approvers a where a.manager_id = p_manager and a.user_id = p_driver
  ) then raise exception 'journey_invalid_approval_contacts'; end if;
  insert into public.journey_approval_contacts (driver_id, manager_id, instructor_id)
  values (p_driver, p_manager, p_instructor)
  on conflict (driver_id) do update set manager_id = excluded.manager_id, instructor_id = excluded.instructor_id;
end;
$$;

create table public.journey_approval_mail (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('personal_expense', 'fine', 'start_date')),
  source_id uuid not null,
  journey_id uuid not null,
  driver_id uuid not null,
  queued_at timestamptz not null default clock_timestamp(),
  available_at timestamptz not null default clock_timestamp(),
  attempts integer not null default 0,
  lease uuid,
  sent_at timestamptz,
  cancelled_at timestamptz,
  failed_at timestamptz
);
alter table public.journey_approval_mail enable row level security;
revoke all on public.journey_approval_mail from public, anon, authenticated;
create index journey_approval_mail_ready on public.journey_approval_mail (available_at, id)
where sent_at is null and cancelled_at is null and failed_at is null;
create unique index journey_approval_mail_current on public.journey_approval_mail (kind, source_id)
where cancelled_at is null;

create function public.journey_queue_approval_mail(
  p_old_kind text, p_new_kind text, p_source uuid, p_journey uuid, p_driver uuid
)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  if p_old_kind is not distinct from p_new_kind then return; end if;
  if p_old_kind is not null then
    update public.journey_approval_mail set cancelled_at = clock_timestamp()
    where source_id = p_source and kind = p_old_kind and cancelled_at is null;
  end if;
  if p_new_kind is not null then
    insert into public.journey_approval_mail (kind, source_id, journey_id, driver_id)
    values (p_new_kind, p_source, p_journey, p_driver);
  end if;
end;
$$;

create function public.journey_queue_expense_approval_mail()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  old_kind text;
  new_kind text;
begin
  if tg_op <> 'INSERT' and old.approved_at is null then
    old_kind := case when old.expense_type = 'fine' then 'fine'
      when old.payment_method = 'personal' then 'personal_expense' end;
  end if;
  if tg_op <> 'DELETE' and new.approved_at is null then
    new_kind := case when new.expense_type = 'fine' then 'fine'
      when new.payment_method = 'personal' then 'personal_expense' end;
  end if;
  if tg_op = 'DELETE' then
    perform public.journey_queue_approval_mail(old_kind, null, old.id, old.journey_id, old.recorded_by);
  else
    perform public.journey_queue_approval_mail(old_kind, new_kind, new.id, new.journey_id, new.recorded_by);
  end if;
  return null;
end;
$$;

create trigger journey_queue_expense_approval_mail
after insert or update of approved_at, expense_type, payment_method or delete on public.journey_expenses
for each row execute function public.journey_queue_expense_approval_mail();

create function public.journey_queue_start_approval_mail()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  old_kind text;
  new_kind text;
begin
  if tg_op <> 'INSERT' and old.start_date_status = 'pending' then old_kind := 'start_date'; end if;
  if tg_op <> 'DELETE' and new.start_date_status = 'pending' then new_kind := 'start_date'; end if;
  if tg_op = 'DELETE' then
    perform public.journey_queue_approval_mail(old_kind, null, old.id, old.id, old.driver_id);
  else
    perform public.journey_queue_approval_mail(old_kind, new_kind, new.id, new.id, new.driver_id);
  end if;
  return null;
end;
$$;

create trigger journey_queue_start_approval_mail
after insert or update of start_date_status or delete on public.journey_sheets
for each row execute function public.journey_queue_start_approval_mail();

create function public.journey_claim_approval_mail()
returns table (id uuid, lease uuid, kind text, recipient text)
language sql volatile security definer set search_path = ''
as $$
  with due as (
    select q.id, u.email::text as recipient
    from public.journey_approval_mail q
    join public.journey_sheets j on j.id = q.journey_id
    join public.journey_approval_contacts c on c.driver_id = q.driver_id
    left join public.journey_manager_approvers a on a.manager_id = c.manager_id and q.kind = 'personal_expense'
    left join public.managers m on m.id::text = a.manager_id
    join public.profiles p on p.id = case when q.kind = 'personal_expense' then a.user_id else c.instructor_id end
    join auth.users u on u.id = p.id
    where q.sent_at is null and q.cancelled_at is null and q.failed_at is null and q.attempts < 7
      and q.available_at <= statement_timestamp() and p.is_active is distinct from false and p.id <> q.driver_id
      and nullif(btrim(u.email), '') is not null
      and ((q.kind = 'personal_expense' and m.is_active is distinct from false
        and m.transport_mode::text = public.journey_approval_mode(j))
        or (q.kind in ('fine', 'start_date') and p.role::text =
          case public.journey_approval_mode(j) when 'car_transporter' then 'instructor' when 'truck' then 'truck_instructor' end))
    order by q.available_at, q.id
    limit 5 for update of q skip locked
  )
  update public.journey_approval_mail q
  set lease = gen_random_uuid(), available_at = clock_timestamp() + interval '2 minutes', attempts = q.attempts + 1
  from due where due.id = q.id
  returning q.id, q.lease, q.kind, due.recipient
$$;

create function public.journey_complete_approval_mail(p_id uuid, p_lease uuid, p_sent boolean)
returns void language sql volatile security definer set search_path = ''
as $$
  update public.journey_approval_mail q
  set sent_at = case when p_sent then clock_timestamp() else q.sent_at end,
    failed_at = case when not p_sent and q.attempts >= 7 then clock_timestamp() else q.failed_at end,
    available_at = clock_timestamp() + make_interval(mins => least(60, (2 ^ q.attempts)::integer)),
    lease = null
  where q.id = p_id and q.lease = p_lease
$$;

revoke all on function public.journey_contact_driver_mode(text), public.journey_approval_contact_options(text),
  public.journey_set_approval_contacts(uuid, text, uuid), public.journey_queue_approval_mail(text, text, uuid, uuid, uuid),
  public.journey_queue_expense_approval_mail(), public.journey_queue_start_approval_mail(),
  public.journey_claim_approval_mail(), public.journey_complete_approval_mail(uuid, uuid, boolean)
  from public, anon, authenticated;
grant execute on function public.journey_approval_contact_options(text),
  public.journey_set_approval_contacts(uuid, text, uuid) to authenticated;
grant execute on function public.journey_claim_approval_mail(),
  public.journey_complete_approval_mail(uuid, uuid, boolean) to service_role;

notify pgrst, 'reload schema';
commit;
