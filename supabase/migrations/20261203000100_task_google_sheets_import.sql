begin;

-- The spreadsheet is the source. Stop the previous export for existing installations.
drop trigger if exists task_sheets_queue_result on public.tasks;
do $$
begin
  if to_regclass('cron.job') is not null then
    execute $sql$select cron.unschedule(jobid) from cron.job where jobname = 'task-google-sheets'$sql$;
  end if;
end;
$$;

alter table public.tasks
  add column google_worksheet_gid text
    check (google_worksheet_gid is null or (
      google_spreadsheet_id is not null and google_worksheet_gid ~ '^[0-9]{1,10}$'
    )),
  add column google_result_score text,
  add column google_result_at timestamptz;

create index task_google_sheets_sources
  on public.tasks (google_spreadsheet_id, google_worksheet_gid)
  where google_worksheet_gid is not null;

create function public.task_sheets_protect_import()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  source_changed boolean;
  result_changed boolean;
  request_role text := auth.role();
begin
  if auth.uid() is null and request_role is distinct from 'anon' then return new; end if;
  if tg_op = 'INSERT' then
    source_changed := new.google_worksheet_gid is not null;
    result_changed := new.google_result_at is not null or new.google_result_score is not null;
  else
    source_changed := new.google_worksheet_gid is distinct from old.google_worksheet_gid;
    result_changed := row(new.google_result_at, new.google_result_score)
      is distinct from row(old.google_result_at, old.google_result_score);
  end if;
  if result_changed or (source_changed and not exists (
    select from public.profiles p
    where p.id = auth.uid() and p.role::text = 'admin' and p.is_active is distinct from false
  )) then
    raise exception 'task_import_forbidden' using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger task_sheets_protect_import
before insert or update on public.tasks
for each row execute function public.task_sheets_protect_import();

create function public.task_sheets_import_result(
  p_spreadsheet_id text, p_worksheet_gid text, p_driver_name text, p_submitted_at text, p_score text
)
returns text language plpgsql security definer set search_path = ''
as $$
declare
  submission_time timestamptz;
  normalized_driver_name text := lower(btrim(regexp_replace(p_driver_name, '[[:space:]]+', ' ', 'g')));
  candidate public.tasks;
  matched public.tasks;
  open_count integer := 0;
  done_count integer := 0;
begin
  begin
    submission_time := case when p_submitted_at ~ '(Z|[+-][0-9]{2}:[0-9]{2})$'
      then p_submitted_at::timestamptz
      else p_submitted_at::timestamp at time zone 'Europe/Vilnius' end;
  exception when invalid_datetime_format or datetime_field_overflow then
    return 'invalid_timestamp';
  end;
  if submission_time > statement_timestamp() + interval '10 minutes' then
    return 'invalid_timestamp';
  end if;

  for candidate in
    select t.* from public.tasks t
    join public.profiles p on p.id = t.driver_id
    join public.instructions i on i.id = t.instruction_id
    where t.google_spreadsheet_id = p_spreadsheet_id and t.google_worksheet_gid = p_worksheet_gid
      and nullif(btrim(i.test_url), '') is not null
      and p.is_active is distinct from false
      and lower(btrim(regexp_replace(p.full_name, '[[:space:]]+', ' ', 'g'))) = normalized_driver_name
      and t.created_at <= submission_time
    order by t.id
    for update of t
  loop
    if candidate.status = 'done' then
      done_count := done_count + 1;
      if open_count = 0 then matched := candidate; end if;
    else
      open_count := open_count + 1;
      matched := candidate;
    end if;
  end loop;

  if open_count = 0 and done_count = 0 then return 'task_not_found'; end if;
  if open_count > 1 or (open_count = 0 and done_count > 1) then return 'ambiguous_task'; end if;
  if matched.google_result_at > submission_time then return 'unchanged'; end if;
  if matched.google_result_at = submission_time and matched.google_result_score = p_score then
    return 'unchanged';
  end if;
  if matched.google_result_at = submission_time then return 'ambiguous_timestamp'; end if;

  update public.tasks t
    set google_result_score = p_score,
      google_result_at = submission_time,
      test_submitted_at = case when t.status = 'done' then t.test_submitted_at
        else greatest(t.test_submitted_at, submission_time) end
    where t.id = matched.id;
  return 'imported';
end;
$$;

revoke all on function public.task_sheets_protect_import(),
  public.task_sheets_import_result(text, text, text, text, text) from public, anon, authenticated;
grant execute on function public.task_sheets_import_result(text, text, text, text, text) to service_role;

commit;
