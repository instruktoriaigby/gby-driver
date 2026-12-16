begin;

alter table public.tasks
  add column review_requested boolean not null default false,
  add column google_spreadsheet_id text
    check (google_spreadsheet_id ~ '^[A-Za-z0-9_-]{1,256}$');

create table public.task_sheets_exports (
  spreadsheet_id text not null,
  task_id text not null,
  row_number integer not null check (row_number >= 2),
  result jsonb,
  revision bigint not null default 1,
  available_at timestamptz,
  lease_id uuid,
  lease_until timestamptz,
  last_error text,
  primary key (spreadsheet_id, task_id),
  unique (spreadsheet_id, row_number)
);

alter table public.task_sheets_exports enable row level security;
revoke all on public.task_sheets_exports from public, anon, authenticated;
create index task_sheets_exports_ready on public.task_sheets_exports (available_at)
  where available_at is not null;

create function public.task_sheets_check_settings()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  actor_role text;
  spreadsheet_changed boolean;
  review_changed boolean;
begin
  spreadsheet_changed := case when tg_op = 'INSERT' then new.google_spreadsheet_id is not null
    else new.google_spreadsheet_id is distinct from old.google_spreadsheet_id end;
  review_changed := case when tg_op = 'INSERT' then new.review_requested
    else new.review_requested is distinct from old.review_requested end;
  if not (spreadsheet_changed or review_changed) then return new; end if;
  if auth.uid() is null and auth.role() is distinct from 'anon' then return new; end if;

  select p.role::text into actor_role
  from public.profiles p where p.id = auth.uid() and p.is_active is distinct from false;
  if actor_role = 'admin' then return new; end if;
  if spreadsheet_changed or not coalesce(
    actor_role = case new.transport_mode::text
      when 'truck' then 'truck_instructor' when 'car_transporter' then 'instructor' end
    and tg_op = 'INSERT', false
  ) then
    raise exception 'task_settings_forbidden' using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger task_sheets_check_settings
before insert or update on public.tasks
for each row execute function public.task_sheets_check_settings();

create function public.task_sheets_queue_result()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  export_row integer;
  result_status text;
begin
  if tg_op = 'DELETE' or (tg_op = 'UPDATE' and old.google_spreadsheet_id is distinct from new.google_spreadsheet_id) then
    if old.google_spreadsheet_id is not null then
      update public.task_sheets_exports
        set result = null, available_at = null, revision = revision + 1, last_error = null
        where spreadsheet_id = old.google_spreadsheet_id and task_id = old.id::text;
    end if;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  if new.google_spreadsheet_id is null then return new; end if;
  if tg_op = 'UPDATE' and
    row(new.google_spreadsheet_id, new.title, new.driver_id, new.task_type, new.status, new.review_requested,
        new.test_submitted_at, new.approved_at, new.score, new.instructor_comment)
    is not distinct from
    row(old.google_spreadsheet_id, old.title, old.driver_id, old.task_type, old.status, old.review_requested,
        old.test_submitted_at, old.approved_at, old.score, old.instructor_comment)
  then return new; end if;

  select row_number into export_row from public.task_sheets_exports
    where spreadsheet_id = new.google_spreadsheet_id and task_id = new.id::text;
  if export_row is null then
    perform pg_advisory_xact_lock(hashtextextended('gby-task-sheets:' || new.google_spreadsheet_id, 0));
    select coalesce(max(row_number), 1) + 1 into export_row from public.task_sheets_exports
      where spreadsheet_id = new.google_spreadsheet_id;
  end if;

  result_status := case
    when new.status = 'done' then 'Įvykdyta'
    when coalesce(new.task_type::text, 'standard') not in ('loading_scheme', 'truck_acceptance_review')
      and (new.review_requested or new.test_submitted_at is not null) then 'Reikia patvirtinti'
    else 'Laukiama'
  end;
  insert into public.task_sheets_exports (spreadsheet_id, task_id, row_number, result, available_at)
  values (new.google_spreadsheet_id, new.id::text, export_row,
    jsonb_build_array(new.id::text, new.title, coalesce(new.driver_id::text, ''), result_status,
      coalesce(new.score::text, ''), coalesce(new.instructor_comment, ''),
      coalesce(new.test_submitted_at::text, ''), coalesce(new.approved_at::text, ''), clock_timestamp()),
    clock_timestamp())
  on conflict (spreadsheet_id, task_id) do update
    set result = excluded.result, available_at = excluded.available_at,
      revision = public.task_sheets_exports.revision + 1, last_error = null;
  return new;
end;
$$;

create trigger task_sheets_queue_result
after insert or update or delete on public.tasks
for each row execute function public.task_sheets_queue_result();

create function public.task_sheets_claim()
returns setof public.task_sheets_exports language sql security definer set search_path = ''
as $$
  with ready as (
    select spreadsheet_id, task_id from public.task_sheets_exports
    where available_at <= clock_timestamp()
      and (lease_until is null or lease_until < clock_timestamp())
    order by available_at, spreadsheet_id, task_id
    limit 10 for update skip locked
  )
  update public.task_sheets_exports e
    set lease_id = gen_random_uuid(), lease_until = clock_timestamp() + interval '2 minutes'
    from ready
    where e.spreadsheet_id = ready.spreadsheet_id and e.task_id = ready.task_id
    returning e.*;
$$;

create function public.task_sheets_finish(p_spreadsheet_id text, p_task_id text, p_lease_id uuid, p_revision bigint, p_error text)
returns void language sql security definer set search_path = ''
as $$
  update public.task_sheets_exports
    set lease_id = null, lease_until = null,
      last_error = case when revision = p_revision then p_error else last_error end,
      available_at = case
        when revision <> p_revision then available_at
        when p_error is not null then clock_timestamp() + interval '5 minutes'
        else null
      end
    where spreadsheet_id = p_spreadsheet_id and task_id = p_task_id and lease_id = p_lease_id;
$$;

revoke all on function public.task_sheets_check_settings(), public.task_sheets_queue_result(),
  public.task_sheets_claim(), public.task_sheets_finish(text, text, uuid, bigint, text)
  from public, anon, authenticated;
grant execute on function public.task_sheets_claim(), public.task_sheets_finish(text, text, uuid, bigint, text)
  to service_role;

commit;
