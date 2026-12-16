begin;

alter table public.journey_bonuses add column if not exists daily_salary_rate numeric(10,2) check (daily_salary_rate >= 0);

-- The existing bonus editor does not edit payroll rates.
do $$
declare
  definition text := pg_get_functiondef('public.journey_read_bonuses(uuid)'::regprocedure);
  original constant text := 'to_jsonb(b) - ''journey_id''';
  revised constant text := 'to_jsonb(b) - array[''journey_id'', ''daily_salary_rate'']';
begin
  if strpos(definition, revised) > 0 then return; end if;
  if strpos(definition, original) = 0 then raise exception 'journey_bonus_source_changed'; end if;
  execute replace(definition, original, revised);
end;
$$;

create table if not exists public.journey_payroll_batches (
  id uuid primary key default gen_random_uuid(),
  fleet text not null check (fleet in ('truck', 'car_transporter')),
  created_by uuid not null,
  created_at timestamptz not null default now(),
  manager_id uuid references public.managers(id),
  manager_user uuid,
  completed_at timestamptz,
  reports jsonb not null,
  check ((fleet = 'truck') = (manager_id is not null and manager_user is not null))
);

create table if not exists public.journey_payroll_mail (
  id uuid primary key default gen_random_uuid(),
  batch_id uuid not null references public.journey_payroll_batches(id),
  recipient text not null,
  available_at timestamptz not null default now(),
  attempts integer not null default 0,
  lease uuid,
  sent_at timestamptz,
  failed_at timestamptz,
  unique (batch_id, recipient)
);

create index if not exists journey_payroll_mail_due on public.journey_payroll_mail (available_at, id)
  where sent_at is null and failed_at is null;
alter table public.journey_payroll_batches enable row level security;
alter table public.journey_payroll_mail enable row level security;
revoke all on public.journey_payroll_batches, public.journey_payroll_mail from public, anon, authenticated;

create or replace function public.journey_payroll_managers()
returns table (id uuid, name text, user_id uuid)
language sql stable security definer set search_path = ''
as $$
  select m.id, m.full_name::text, p.id
  from public.managers m join public.journey_manager_approvers a on a.manager_id = m.id::text
  join public.profiles p on p.id = a.user_id
  where m.transport_mode::text = 'truck' and m.is_active is distinct from false
    and p.is_active is distinct from false
    and 'truck' = any (public.journey_report_modes())
  order by m.full_name, m.id
$$;

create or replace function public.journey_payroll_create(p_ids uuid[], p_fleet text, p_manager_id uuid)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  reports jsonb;
  assigned_user uuid;
  new_id uuid;
begin
  if not coalesce(p_fleet = any (public.journey_report_modes()), false) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if coalesce(cardinality(p_ids), 0) not between 1 and 100 then raise exception 'payroll_selection'; end if;
  if p_fleet = 'truck' then
    select user_id into assigned_user from public.journey_payroll_managers() where id = p_manager_id;
    if assigned_user is null then raise exception 'payroll_manager'; end if;
  elsif p_manager_id is not null then
    raise exception 'payroll_manager';
  end if;
  select jsonb_agg(to_jsonb(r) order by r.journey->>'ended_at' desc, r.journey->>'id')
    into reports
  from public.journey_accounting_rows(p_ids) r where r.journey->>'transport_mode' = p_fleet;
  if jsonb_array_length(reports) is distinct from cardinality(p_ids) then raise exception 'payroll_selection'; end if;

  insert into public.journey_payroll_batches (fleet, created_by, manager_id, manager_user, completed_at, reports)
  values (p_fleet, auth.uid(), p_manager_id, assigned_user,
    case when p_fleet = 'car_transporter' then now() end, reports) returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.journey_payroll_can_manage(b public.journey_payroll_batches)
returns boolean language sql stable set search_path = ''
as $$
  select (b.created_by = auth.uid() or public.journey_is_admin()) and b.fleet = any (public.journey_report_modes())
$$;

create or replace function public.journey_payroll_is_manager(b public.journey_payroll_batches)
returns boolean language sql stable security definer set search_path = ''
as $$
  select b.manager_user = auth.uid() and b.created_at >= now() - interval '30 days' and exists (
    select from public.journey_manager_approvers a join public.managers m on m.id::text = a.manager_id
    join public.profiles p on p.id = a.user_id
    where a.manager_id = b.manager_id::text and a.user_id = auth.uid() and m.transport_mode::text = 'truck'
      and m.is_active is distinct from false and p.is_active is distinct from false
  )
$$;

create or replace function public.journey_payroll_list()
returns table (id uuid, fleet text, created_at timestamptz, manager text, completed boolean, trip_count integer)
language sql stable security definer set search_path = ''
as $$
  select b.id, b.fleet, b.created_at, m.full_name::text, b.completed_at is not null, jsonb_array_length(b.reports)
  from public.journey_payroll_batches b left join public.managers m on m.id = b.manager_id
  where public.journey_payroll_can_manage(b)
  order by b.created_at desc, b.id desc limit 50
$$;

create or replace function public.journey_payroll_read(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  batch public.journey_payroll_batches;
  office boolean;
begin
  select * into batch from public.journey_payroll_batches where id = p_id;
  office := public.journey_payroll_can_manage(batch);
  if not found or not (office is true or public.journey_payroll_is_manager(batch) is true) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  return jsonb_build_object('fleet', batch.fleet, 'completed', batch.completed_at is not null, 'office', office is true,
    'can_fill', batch.completed_at is null and public.journey_payroll_is_manager(batch),
    'rows', (select jsonb_agg(jsonb_build_object(
      'id', r->'journey'->'id', 'driver', r->'journey'->'driver_name', 'truck', r->'journey'->'truck_number',
      'started', r->'journey'->'started_at', 'ended', r->'journey'->'ended_at', 'days', r->'work_days',
      'rate', r->'bonuses'->'daily_salary_rate', 'bonus', r->'bonuses'->'manager_bonus') order by ord)
      from jsonb_array_elements(batch.reports) with ordinality as item(r, ord)),
    'mail', case when office then (
      select coalesce(jsonb_agg(jsonb_build_object('recipient', m.recipient,
        'status', case when m.sent_at is not null then 'sent' when m.failed_at is not null then 'failed' else 'queued' end)
        order by m.recipient), '[]'::jsonb) from public.journey_payroll_mail m where m.batch_id = p_id
    ) end);
end;
$$;

create or replace function public.journey_payroll_submit(p_id uuid, p_values jsonb)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  batch public.journey_payroll_batches;
  entry record;
  saved public.journey_bonuses;
begin
  select * into batch from public.journey_payroll_batches where id = p_id for update;
  if not found or public.journey_payroll_is_manager(batch) is not true then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if batch.completed_at is not null then return; end if;
  if jsonb_typeof(p_values) is distinct from 'array' then raise exception 'payroll_values'; end if;
  if jsonb_array_length(p_values) <> jsonb_array_length(batch.reports) or exists (
    select from jsonb_to_recordset(p_values) as v(id uuid, rate numeric, bonus numeric)
    where id is null or rate is null or bonus is null or rate not between 0 and 99999999.99
      or bonus not between 0 and 99999999.99 or rate <> round(rate, 2) or bonus <> round(bonus, 2)
  ) or (select count(distinct value->>'id') from jsonb_array_elements(p_values)) <> jsonb_array_length(batch.reports)
  then raise exception 'payroll_values'; end if;

  for entry in
    select (r->'journey'->>'id')::uuid as id, r->'journey' as trip, r->'bonuses' as previous, v.rate, v.bonus
    from jsonb_array_elements(batch.reports) r
    left join jsonb_to_recordset(p_values) as v(id uuid, rate numeric, bonus numeric)
      on v.id = (r->'journey'->>'id')::uuid
    order by (r->'journey'->>'id')::uuid
  loop
    if entry.rate is null then raise exception 'payroll_values'; end if;
    perform from public.journey_sheets j where j.id = entry.id and j.ended_at is not null
      and public.journey_approval_mode(j) = 'truck'
      and j.started_at = (entry.trip->>'started_at')::timestamptz and j.ended_at = (entry.trip->>'ended_at')::timestamptz
      and j.driver_id is not distinct from (entry.trip->>'driver_id')::uuid
      and j.driver_name = entry.trip->>'driver_name' and j.truck_number = entry.trip->>'truck_number'
    for update;
    if not found then raise exception 'payroll_trip_changed'; end if;
    select * into saved from public.journey_bonuses where journey_id = entry.id;
    if saved.daily_salary_rate is distinct from (entry.previous->>'daily_salary_rate')::numeric
      or coalesce(saved.manager_bonus, 0) is distinct from coalesce((entry.previous->>'manager_bonus')::numeric, 0)
    then raise exception 'payroll_trip_changed'; end if;
    insert into public.journey_bonuses (journey_id, daily_salary_rate, manager_bonus)
    values (entry.id, entry.rate, entry.bonus)
    on conflict (journey_id) do update set daily_salary_rate = excluded.daily_salary_rate, manager_bonus = excluded.manager_bonus;
  end loop;

  update public.journey_payroll_batches set completed_at = now(), reports = (
    select jsonb_agg(jsonb_set(r, '{bonuses}', coalesce(nullif(r->'bonuses', 'null'), '{}'::jsonb)
      || jsonb_build_object('daily_salary_rate', v.rate, 'manager_bonus', v.bonus)) order by ord)
    from jsonb_array_elements(batch.reports) with ordinality as item(r, ord)
    join jsonb_to_recordset(p_values) as v(id uuid, rate numeric, bonus numeric) on v.id = (r->'journey'->>'id')::uuid
  ) where id = p_id;
end;
$$;

create or replace function public.journey_payroll_queue(p_id uuid, p_recipients text[])
returns void language plpgsql security definer set search_path = ''
as $$
declare
  batch public.journey_payroll_batches;
begin
  select * into batch from public.journey_payroll_batches where id = p_id for update;
  if not found or public.journey_payroll_can_manage(batch) is not true then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if batch.completed_at is null then raise exception 'payroll_incomplete'; end if;
  if coalesce(cardinality(p_recipients), 0) not between 1 and 10 or exists (
    select from unnest(p_recipients) address where address is null or length(btrim(address)) > 254
      or btrim(address) !~ '^[^[:space:]@,;<>]+@[^[:space:]@,;<>]+[.][^[:space:]@,;<>]+$'
  ) then raise exception 'payroll_recipients'; end if;

  insert into public.journey_payroll_mail (batch_id, recipient)
  select distinct p_id, lower(btrim(address)) from unnest(p_recipients) address
  on conflict (batch_id, recipient) do update set failed_at = null, available_at = now(), attempts = 0, lease = null
  where journey_payroll_mail.failed_at is not null;
end;
$$;

create or replace function public.journey_payroll_mail_claim()
returns table (id uuid, lease uuid, recipient text, fleet text, reports jsonb)
language sql volatile security definer set search_path = ''
as $$
  with expired as (
    update public.journey_payroll_mail m set failed_at = clock_timestamp(), lease = null
    where m.sent_at is null and m.failed_at is null and m.attempts >= 7 and m.available_at <= statement_timestamp()
  ), due as (
    select m.id from public.journey_payroll_mail m
    where m.sent_at is null and m.failed_at is null and m.attempts < 7 and m.available_at <= statement_timestamp()
    order by m.available_at, m.id limit 2 for update skip locked
  )
  update public.journey_payroll_mail m
  set lease = gen_random_uuid(), attempts = m.attempts + 1, available_at = clock_timestamp() + interval '2 minutes'
  from due, public.journey_payroll_batches b where m.id = due.id and m.batch_id = b.id
  returning m.id, m.lease, m.recipient, b.fleet, b.reports
$$;

create or replace function public.journey_payroll_mail_complete(p_id uuid, p_lease uuid, p_sent boolean)
returns void language sql volatile security definer set search_path = ''
as $$
  update public.journey_payroll_mail m
  set sent_at = case when p_sent then clock_timestamp() end,
    failed_at = case when not p_sent and attempts >= 7 then clock_timestamp() end,
    available_at = clock_timestamp() + make_interval(mins => least(60, power(2, least(7, attempts))::integer)),
    lease = null
  where m.id = p_id and m.lease = p_lease
$$;

revoke all on function public.journey_payroll_managers(), public.journey_payroll_create(uuid[], text, uuid),
  public.journey_payroll_can_manage(public.journey_payroll_batches), public.journey_payroll_is_manager(public.journey_payroll_batches),
  public.journey_payroll_list(), public.journey_payroll_read(uuid), public.journey_payroll_submit(uuid, jsonb), public.journey_payroll_queue(uuid, text[]),
  public.journey_payroll_mail_claim(), public.journey_payroll_mail_complete(uuid, uuid, boolean)
  from public, anon, authenticated;
grant execute on function public.journey_payroll_managers(), public.journey_payroll_create(uuid[], text, uuid),
  public.journey_payroll_list(), public.journey_payroll_read(uuid), public.journey_payroll_submit(uuid, jsonb), public.journey_payroll_queue(uuid, text[])
  to authenticated;
grant execute on function public.journey_payroll_mail_claim(), public.journey_payroll_mail_complete(uuid, uuid, boolean)
  to service_role;

notify pgrst, 'reload schema';
commit;
