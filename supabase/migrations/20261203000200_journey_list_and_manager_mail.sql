begin;

create function public.journey_selected_report_rows(p_ids uuid[])
returns table (journey jsonb, fuel_purchased numeric, cutoff_at timestamptz)
language sql stable security definer set search_path = ''
as $$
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
  where cardinality(p_ids) <= 200 and j.id = any(p_ids)
    and public.journey_approval_mode(j) = any ((select public.journey_report_modes())::text[])
$$;

create function public.journey_pending_review_counts()
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'expenses', (select count(*) from public.journey_pending_expenses()),
    'startDates', (select count(*) from public.journey_pending_start_dates())
  )
$$;

alter table public.journey_approval_mail
  drop constraint journey_approval_mail_kind_check,
  add constraint journey_approval_mail_kind_check
    check (kind in ('personal_expense', 'fine', 'start_date', 'manager_fine')),
  add column manager_id uuid references public.managers(id) on delete set null;

create function public.journey_manager_mail_targets(p_mode text, p_driver uuid)
returns table (manager_id uuid, name text, email text)
language sql stable security definer set search_path = ''
as $$
  select m.id, m.full_name::text, address.email
  from public.managers m
  join public.journey_manager_approvers a on a.manager_id = m.id::text
  join public.profiles p on p.id = a.user_id and p.is_active is distinct from false
  join auth.users u on u.id = p.id
  left join auth.users driver on driver.id = p_driver
  cross join lateral (select coalesce(nullif(btrim(m.email), ''), nullif(btrim(u.email), '')) as email) address
  where m.is_active is distinct from false and m.transport_mode::text = p_mode and p.id <> p_driver
    and address.email ~ '^[^[:space:]@,;<>]+@[^[:space:]@,;<>]+$'
    and lower(address.email) is distinct from lower(driver.email)
$$;

create function public.journey_expense_mail_options(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  scope record;
  managers jsonb;
begin
  select e.recorded_by, public.journey_approval_mode(j) as mode,
    coalesce(e.approval_manager_id::text, c.manager_id) as preferred
  into scope
  from public.journey_expenses e
  join public.journey_sheets j on j.id = e.journey_id
  left join public.journey_approval_contacts c on c.driver_id = e.recorded_by
  where e.id = p_id and e.approved_at is null and (e.payment_method = 'personal' or e.expense_type = 'fine')
    and e.recorded_by <> auth.uid()
    and public.journey_approval_mode(j) = any ((select public.journey_expense_approval_modes())::text[]);
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;

  select coalesce(jsonb_agg(jsonb_build_object('id', target.manager_id, 'name', target.name)
    order by target.name, target.manager_id), '[]'::jsonb) into managers
  from public.journey_manager_mail_targets(scope.mode, scope.recorded_by) target;
  return jsonb_build_object('preferred', scope.preferred, 'managers', managers);
end;
$$;

create function public.journey_send_expense_to_manager(p_id uuid, p_manager_id uuid)
returns text language plpgsql security definer set search_path = ''
as $$
declare
  scope record;
  mail_kind text;
  job public.journey_approval_mail;
begin
  select e.expense_type, e.journey_id, e.recorded_by, public.journey_approval_mode(j) as mode into scope
  from public.journey_expenses e join public.journey_sheets j on j.id = e.journey_id
  where e.id = p_id and e.approved_at is null and (e.payment_method = 'personal' or e.expense_type = 'fine')
    and e.recorded_by <> auth.uid()
    and public.journey_approval_mode(j) = any ((select public.journey_expense_approval_modes())::text[])
  for update of e;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if not exists (
    select from public.journey_manager_mail_targets(scope.mode, scope.recorded_by) target
    where target.manager_id = p_manager_id
  ) then raise exception 'journey_manager_unavailable'; end if;

  mail_kind := case when scope.expense_type = 'fine' then 'manager_fine' else 'personal_expense' end;
  select q.* into job from public.journey_approval_mail q
  where q.kind = mail_kind and q.source_id = p_id and q.cancelled_at is null for update;
  if found then
    if job.sent_at is not null then return 'sent'; end if;
    if job.lease is not null and job.available_at > clock_timestamp() then return 'queued'; end if;
    update public.journey_approval_mail set manager_id = p_manager_id, available_at = clock_timestamp(),
      attempts = 0, failed_at = null, lease = null
    where id = job.id;
  else
    insert into public.journey_approval_mail (kind, source_id, journey_id, driver_id, manager_id)
    values (mail_kind, p_id, scope.journey_id, scope.recorded_by, p_manager_id);
  end if;
  return 'queued';
end;
$$;

create function public.journey_expense_mail_status(p_ids uuid[])
returns table (expense_id uuid, state text, sent_at timestamptz, resolved boolean)
language sql stable security definer set search_path = ''
as $$
  select e.id,
    case when mail.sent_at is not null then 'sent'
      when e.approved_at is null and mail.cancelled_at is null and (mail.failed_at is not null
        or (mail.manager_id is not null and not exists (
          select from public.journey_manager_mail_targets(public.journey_approval_mode(j), e.recorded_by) target
          where target.manager_id = mail.manager_id
        ))) then 'failed'
      when e.approved_at is null and mail.cancelled_at is null
        and (mail.manager_id is not null or mail.attempts > 0) then 'queued'
      else 'unsent' end,
    mail.sent_at, e.approved_at is not null
  from public.journey_expenses e
  join public.journey_sheets j on j.id = e.journey_id
  left join lateral (
    select q.* from public.journey_approval_mail q
    where q.source_id = e.id and q.kind = case when e.expense_type = 'fine' then 'manager_fine' else 'personal_expense' end
    order by (q.cancelled_at is null) desc, q.queued_at desc, q.id desc limit 1
  ) mail on true
  where cardinality(p_ids) <= 200 and e.id = any(p_ids)
    and (e.payment_method = 'personal' or e.expense_type = 'fine') and e.recorded_by <> auth.uid()
    and public.journey_approval_mode(j) = any ((select public.journey_expense_approval_modes())::text[])
$$;

create or replace function public.journey_queue_expense_approval_mail()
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
  if old_kind = 'fine' and new_kind is distinct from 'fine' then
    perform public.journey_queue_approval_mail('manager_fine', null, old.id, old.journey_id, old.recorded_by);
  end if;
  if tg_op = 'DELETE' then
    perform public.journey_queue_approval_mail(old_kind, null, old.id, old.journey_id, old.recorded_by);
  else
    perform public.journey_queue_approval_mail(old_kind, new_kind, new.id, new.journey_id, new.recorded_by);
  end if;
  return null;
end;
$$;

drop function public.journey_claim_approval_mail();
create function public.journey_claim_approval_mail()
returns table (id uuid, lease uuid, kind text, recipient text, source_id uuid, manual boolean)
language sql volatile security definer set search_path = ''
as $$
  with due as (
    select q.id, target.email as recipient
    from public.journey_approval_mail q
    join public.journey_sheets j on j.id = q.journey_id
    left join public.journey_approval_contacts c on c.driver_id = q.driver_id
    left join public.journey_expenses e on e.id = q.source_id and q.kind <> 'start_date'
    left join public.managers m on q.kind = 'personal_expense' and q.manager_id is null
      and m.id::text = coalesce(e.approval_manager_id::text, c.manager_id)
      and m.is_active is distinct from false and m.transport_mode::text = public.journey_approval_mode(j)
    left join public.journey_manager_approvers a on a.manager_id = m.id::text
    left join public.profiles p on p.id = case when q.kind = 'personal_expense' then a.user_id else c.instructor_id end
      and p.is_active is distinct from false and p.id <> q.driver_id
    left join auth.users u on u.id = p.id
    left join auth.users driver on driver.id = q.driver_id
    left join lateral public.journey_manager_mail_targets(public.journey_approval_mode(j), q.driver_id) manager
      on manager.manager_id = q.manager_id
    cross join lateral (
      select case
        when q.manager_id is not null then manager.email
        when q.kind = 'personal_expense' then coalesce(nullif(btrim(m.email), ''), nullif(btrim(u.email), ''))
        when q.kind in ('fine', 'start_date')
          and p.role::text = case public.journey_approval_mode(j) when 'car_transporter' then 'instructor'
            when 'truck' then 'truck_instructor' end then nullif(btrim(u.email), '')
      end as email
    ) target
    where q.sent_at is null and q.cancelled_at is null and q.failed_at is null and q.attempts < 7
      and (q.kind = 'start_date' or (e.id is not null and e.approved_at is null))
      and q.available_at <= statement_timestamp()
      and target.email ~ '^[^[:space:]@,;<>]+@[^[:space:]@,;<>]+$'
      and lower(target.email) is distinct from lower(driver.email)
    order by q.available_at, q.id
    limit 5 for update of q skip locked
  )
  update public.journey_approval_mail q
  set lease = gen_random_uuid(), available_at = clock_timestamp() + interval '2 minutes', attempts = q.attempts + 1
  from due where due.id = q.id
  returning q.id, q.lease, q.kind, due.recipient, q.source_id, q.manager_id is not null
$$;

revoke all on function public.journey_selected_report_rows(uuid[]), public.journey_pending_review_counts(),
  public.journey_manager_mail_targets(text, uuid), public.journey_expense_mail_options(uuid),
  public.journey_send_expense_to_manager(uuid, uuid), public.journey_expense_mail_status(uuid[]),
  public.journey_claim_approval_mail() from public, anon, authenticated;
grant execute on function public.journey_selected_report_rows(uuid[]), public.journey_pending_review_counts(),
  public.journey_expense_mail_options(uuid), public.journey_send_expense_to_manager(uuid, uuid),
  public.journey_expense_mail_status(uuid[]) to authenticated;
grant execute on function public.journey_claim_approval_mail() to service_role;

notify pgrst, 'reload schema';
commit;
