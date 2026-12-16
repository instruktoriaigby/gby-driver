begin;

create table public.journey_approval_notification_recipients (
  email text primary key,
  receives_copy boolean not null default false
);
alter table public.journey_approval_notification_recipients enable row level security;
revoke all on public.journey_approval_notification_recipients from public, anon, authenticated;

alter table public.journey_approval_mail drop constraint journey_approval_mail_kind_check,
  add constraint journey_approval_mail_kind_check check (
    kind in ('personal_expense', 'fine', 'start_date', 'manager_fine', 'start_fuel', 'report_review', 'expense_review'));

create function public.journey_queue_extra_trip_approval_mail()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  old_fuel text;
  new_fuel text;
  old_report text;
  new_report text;
begin
  if tg_op <> 'INSERT' then
    if old.start_fuel_review->>'status' = 'pending' then old_fuel := 'start_fuel'; end if;
    if old.ended_at is not null and old.report_approved_at is null then old_report := 'report_review'; end if;
  end if;
  if tg_op <> 'DELETE' then
    if new.start_fuel_review->>'status' = 'pending' then new_fuel := 'start_fuel'; end if;
    if tg_op = 'UPDATE' and new.ended_at is not null and new.report_approved_at is null
      and new.driver_id is not null then new_report := 'report_review'; end if;
  end if;
  if tg_op = 'DELETE' then
    perform public.journey_queue_approval_mail(old_fuel, null, old.id, old.id, old.driver_id);
    perform public.journey_queue_approval_mail(old_report, null, old.id, old.id, old.driver_id);
  else
    perform public.journey_queue_approval_mail(old_fuel, new_fuel, new.id, new.id, new.driver_id);
    perform public.journey_queue_approval_mail(old_report, new_report, new.id, new.id, new.driver_id);
  end if;
  return null;
end;
$$;

create trigger journey_queue_extra_trip_approval_mail
after insert or update of start_fuel_review, ended_at, report_approved_at or delete on public.journey_sheets
for each row execute function public.journey_queue_extra_trip_approval_mail();

create function public.journey_queue_instructor_expense_mail()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  old_kind text;
  new_kind text;
begin
  if tg_op <> 'INSERT' and old.approved_at is null and old.payment_method = 'personal'
    and old.expense_type <> 'fine' then old_kind := 'expense_review'; end if;
  if tg_op <> 'DELETE' and new.approved_at is null and new.payment_method = 'personal'
    and new.expense_type <> 'fine' then new_kind := 'expense_review'; end if;
  if tg_op = 'DELETE' then
    perform public.journey_queue_approval_mail(old_kind, null, old.id, old.journey_id, old.recorded_by);
  else
    perform public.journey_queue_approval_mail(old_kind, new_kind, new.id, new.journey_id, new.recorded_by);
  end if;
  return null;
end;
$$;

create trigger journey_queue_instructor_expense_mail
after insert or update of approved_at, expense_type, payment_method or delete on public.journey_expenses
for each row execute function public.journey_queue_instructor_expense_mail();

create function public.journey_instructor_notification_addresses(p_mode text, p_driver uuid, p_submitter uuid)
returns text[] language sql stable set search_path = ''
as $$
  with routed as (
    select public.journey_routed_instructor(p_mode, p_driver) as id
  ), eligible as (
    select p.id, lower(btrim(u.email)) as email
    from public.profiles p join auth.users u on u.id = p.id
    where p.is_active is distinct from false and p.id is distinct from p_driver and p.id is distinct from p_submitter
      and p.role::text = case p_mode when 'car_transporter' then 'instructor' when 'truck' then 'truck_instructor' end
      and u.email ~ '^[^[:space:]@,;<>]+@[^[:space:]@,;<>]+$'
      and public.journey_instructor_assignment_allowed(p.id)
  ), picked as (
    select e.email, 1 as priority from eligible e join routed r on e.id = r.id
    union all
    select e.email, 2 from eligible e
    join public.journey_approval_notification_recipients settings on settings.email = e.email and not settings.receives_copy
    where not exists (select from eligible assigned join routed r on r.id = assigned.id)
  ), recipients as (
    select email, priority from picked
    union all
    select email, 3 from public.journey_approval_notification_recipients
    where receives_copy and exists (select from picked)
  )
  select array(select email from recipients group by email order by min(priority), email)
$$;

alter function public.journey_claim_approval_mail() rename to journey_claim_approval_mail_legacy;
revoke all on function public.journey_claim_approval_mail_legacy() from public, anon, authenticated, service_role;
create function public.journey_claim_approval_mail()
returns table (id uuid, lease uuid, kind text, recipient text, source_id uuid, manual boolean, cc text[])
language sql volatile security definer set search_path = ''
as $$
  with due as (
    select q.id, target.addresses
    from public.journey_approval_mail q
    join public.journey_sheets j on j.id = q.journey_id
    left join public.journey_expenses e on e.id = q.source_id
      and q.kind in ('personal_expense', 'manager_fine', 'fine', 'expense_review')
    left join public.managers m on q.kind = 'personal_expense' and q.manager_id is null
      and m.id::text = coalesce(e.approval_manager_id::text, (
        select c.manager_id from public.journey_approval_contacts c where c.driver_id = q.driver_id))
      and m.is_active is distinct from false and m.transport_mode::text = public.journey_approval_mode(j)
    left join public.journey_manager_approvers a on a.manager_id = m.id::text
    left join public.profiles p on p.id = a.user_id and p.is_active is distinct from false and p.id <> q.driver_id
    left join auth.users u on u.id = p.id
    left join auth.users driver on driver.id = q.driver_id
    left join lateral public.journey_manager_mail_targets(public.journey_approval_mode(j), q.driver_id) manager
      on manager.manager_id = q.manager_id
    cross join lateral (
      select case
        when q.kind in ('fine', 'start_date', 'start_fuel', 'report_review', 'expense_review')
          then public.journey_instructor_notification_addresses(public.journey_approval_mode(j),
            case when q.kind in ('fine', 'expense_review') then q.driver_id else j.driver_id end, q.driver_id)
        else array[case when q.manager_id is not null then manager.email
          when q.kind = 'personal_expense' then coalesce(nullif(btrim(m.email), ''), nullif(btrim(u.email), ''))
          end] end as addresses
    ) target
    where q.sent_at is null and q.cancelled_at is null and q.failed_at is null and q.attempts < 7
      and case q.kind
        when 'start_date' then j.start_date_status = 'pending'
        when 'start_fuel' then j.start_fuel_review->>'status' = 'pending'
        when 'report_review' then j.ended_at is not null and j.report_approved_at is null
        else e.id is not null and e.approved_at is null end
      and q.available_at <= statement_timestamp()
      and target.addresses[1] ~ '^[^[:space:]@,;<>]+@[^[:space:]@,;<>]+$'
      and lower(target.addresses[1]) is distinct from lower(driver.email)
    order by q.available_at, q.id
    limit 5 for update of q skip locked
  )
  update public.journey_approval_mail q
  set lease = gen_random_uuid(), available_at = clock_timestamp() + interval '2 minutes', attempts = q.attempts + 1
  from due where due.id = q.id
  returning q.id, q.lease, q.kind, due.addresses[1], q.source_id, q.manager_id is not null, due.addresses[2:]
$$;

revoke all on function public.journey_queue_extra_trip_approval_mail(), public.journey_queue_instructor_expense_mail(),
  public.journey_instructor_notification_addresses(text, uuid, uuid), public.journey_claim_approval_mail()
  from public, anon, authenticated;
grant execute on function public.journey_claim_approval_mail() to service_role;

notify pgrst, 'reload schema';
commit;
