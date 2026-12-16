begin;

create table public.journey_fleet_instructors (
  mode text primary key check (mode in ('car_transporter', 'truck')),
  instructor_id uuid not null references auth.users(id) on delete cascade
);
alter table public.journey_fleet_instructors enable row level security;
revoke all on public.journey_fleet_instructors from public, anon, authenticated;

create function public.journey_routed_instructor(p_mode text, p_driver uuid)
returns uuid language sql stable set search_path = ''
as $$
  select p.id
  from (select 1 as priority, c.instructor_id from public.journey_approval_contacts c where c.driver_id = p_driver
    union all
    select 2, f.instructor_id from public.journey_fleet_instructors f where f.mode = p_mode) routes
  join public.profiles p on p.id = routes.instructor_id
  where p.id is distinct from p_driver and p.is_active is distinct from false
    and p.role::text = case p_mode when 'car_transporter' then 'instructor' when 'truck' then 'truck_instructor' end
  order by routes.priority
  limit 1
$$;

create function public.journey_approval_contact_routes(p_mode text)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select public.journey_approval_contact_options(p_mode) || jsonb_build_object(
    'fleet_instructor_id', (select instructor_id from public.journey_fleet_instructors where mode = p_mode))
$$;

create function public.journey_set_fleet_instructor(p_mode text, p_instructor uuid)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  if not public.journey_is_admin() then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if p_mode is null or p_mode not in ('car_transporter', 'truck') or (p_instructor is not null and not exists (
    select from public.profiles p join auth.users u on u.id = p.id
    where p.id = p_instructor and p.is_active is distinct from false and nullif(btrim(u.email), '') is not null
      and p.role::text = case p_mode when 'car_transporter' then 'instructor' when 'truck' then 'truck_instructor' end
  )) then raise exception 'journey_invalid_approval_contacts'; end if;
  if p_instructor is null then
    delete from public.journey_fleet_instructors where mode = p_mode;
  else
    insert into public.journey_fleet_instructors values (p_mode, p_instructor)
    on conflict (mode) do update set instructor_id = excluded.instructor_id;
  end if;
end;
$$;

create or replace function public.journey_claim_approval_mail()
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
    left join public.profiles p on p.id = case when q.kind = 'personal_expense' then a.user_id else public.journey_routed_instructor(public.journey_approval_mode(j), q.driver_id) end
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

revoke all on function public.journey_routed_instructor(text, uuid),
  public.journey_approval_contact_routes(text), public.journey_set_fleet_instructor(text, uuid)
  from public, anon, authenticated;
grant execute on function public.journey_approval_contact_routes(text), public.journey_set_fleet_instructor(text, uuid)
  to authenticated;

notify pgrst, 'reload schema';
commit;
