begin;

create table public.instruction_quiz_completions (
  id uuid primary key default gen_random_uuid(),
  driver_id uuid not null,
  instruction_id text not null,
  transport_mode text not null,
  quiz_id uuid references public.task_quizzes(id),
  test_url text,
  completed_at timestamptz not null,
  source text not null check (source in ('self', 'verified')),
  score text,
  recorded_by uuid not null,
  check ((quiz_id is null) <> (test_url is null))
);
create index instruction_quiz_completions_driver on public.instruction_quiz_completions (driver_id, completed_at desc);
create index task_quizzes_replaces_quiz on public.task_quizzes (replaces_quiz_id) where replaces_quiz_id is not null;

create table public.instruction_quiz_skips (
  id uuid primary key default gen_random_uuid(),
  transport_mode text not null,
  driver_id uuid not null,
  driver_name text not null,
  instruction_id text not null,
  instruction_title text not null,
  quiz_id uuid references public.task_quizzes(id),
  task_title text not null,
  task_description text,
  completed_at timestamptz not null,
  skipped_at timestamptz not null default now(),
  requested_by uuid not null,
  assigned_at timestamptz,
  assigned_by uuid
);
create index instruction_quiz_skips_park on public.instruction_quiz_skips (transport_mode, skipped_at desc, id desc);
alter table public.tasks add column quiz_skip_override_id uuid unique references public.instruction_quiz_skips(id);
alter table public.instruction_quiz_completions enable row level security;
alter table public.instruction_quiz_skips enable row level security;
revoke all on public.instruction_quiz_completions, public.instruction_quiz_skips from public, anon, authenticated;

create function public.instruction_quiz_is_driver(p_id uuid, p_mode text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select from public.profiles p where p.id = p_id and p.is_active is distinct from false
      and p.transport_mode::text = p_mode and (
        (p_mode = 'truck' and p.role::text in ('truck_driver', 'truck_master_driver'))
        or (p_mode = 'car_transporter' and p.role::text in ('driver', 'master_driver')))
  )
$$;

create function public.instruction_quiz_open(p_instruction_id text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', q.id, 'title', q.title,
    'can_submit', public.instruction_quiz_is_driver(auth.uid(), q.transport_mode),
    'questions', (select jsonb_agg(jsonb_build_object('text', item.value->'text', 'kind', item.value->'kind',
      'options', item.value->'options', 'image', item.value->'image') order by item.ordinality)
      from jsonb_array_elements(q.questions) with ordinality item))
  from public.instructions i join public.task_quizzes q on q.id = i.quiz_id
  where i.id::text = p_instruction_id and i.transport_mode::text = q.transport_mode and q.removed_at is null
    and (public.instruction_quiz_is_driver(auth.uid(), q.transport_mode) or public.task_quiz_can_manage(q.transport_mode))
$$;

-- A driver can load question images for an instruction available in their own park.
do $$
declare definition text := pg_get_functiondef('public.task_quiz_can_view_image(text)'::regprocedure);
  anchor constant text := 'public.task_quiz_can_manage(q.transport_mode) or exists (';
begin
  if strpos(definition, anchor) = 0 then raise exception 'quiz_image_source_changed'; end if;
  execute replace(definition, anchor, 'public.task_quiz_can_manage(q.transport_mode) or (
    public.instruction_quiz_is_driver(auth.uid(), q.transport_mode) and q.removed_at is null
    and exists (select from public.instructions i where i.quiz_id = q.id and i.transport_mode::text = q.transport_mode)
  ) or exists (');
end;
$$;

create function public.instruction_quiz_grade(p_questions jsonb, p_answers jsonb)
returns integer language plpgsql immutable set search_path = '' as $$
declare
  question jsonb;
  answer jsonb;
  score integer := 0;
  position integer := 0;
begin
  if jsonb_typeof(p_answers) is distinct from 'array' then raise exception 'quiz_invalid'; end if;
  if jsonb_array_length(p_answers) <> jsonb_array_length(p_questions) then raise exception 'quiz_invalid'; end if;
  for question in select value from jsonb_array_elements(p_questions) loop
    answer := p_answers->position;
    if jsonb_typeof(answer) is distinct from 'array' then raise exception 'quiz_invalid'; end if;
    if jsonb_array_length(answer) not between 1 and jsonb_array_length(question->'options')
      or (question->>'kind' = 'single' and jsonb_array_length(answer) <> 1)
      or exists (select from jsonb_array_elements(answer) a
        where jsonb_typeof(a.value) <> 'number' or (a.value #>> '{}') !~ '^[0-9]$'
          or (a.value #>> '{}')::numeric >= jsonb_array_length(question->'options'))
      or (select count(distinct value) from jsonb_array_elements(answer)) <> jsonb_array_length(answer)
      then raise exception 'quiz_invalid'; end if;
    if answer @> (question->'correct') and (question->'correct') @> answer then score := score + 1; end if;
    position := position + 1;
  end loop;
  return score;
end;
$$;

-- Keep both submission paths on the same grading rules, with or without the answer review migration.
do $$
declare definition text := pg_get_functiondef('public.task_quiz_submit(uuid,jsonb)'::regprocedure);
  grading_start integer := strpos(definition, '  if jsonb_array_length(p_answers) <>');
  grading_end integer := strpos(definition, '  insert into public.task_quiz_results');
begin
  if grading_start = 0 or grading_end <= grading_start then raise exception 'quiz_submit_source_changed'; end if;
  execute substr(definition, 1, grading_start - 1) ||
    '  perform pg_advisory_xact_lock(hashtextextended(assignment.driver_id::text, 25921));
        score := public.instruction_quiz_grade(quiz.questions, p_answers);
        position := jsonb_array_length(quiz.questions);
     ' || substr(definition, grading_end);
end;
$$;

create function public.instruction_quiz_submit(p_instruction_id text, p_quiz_id uuid, p_attempt_id uuid, p_answers jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  quiz public.task_quizzes;
  result public.instruction_quiz_completions;
  question_count integer;
  correct_count integer;
begin
  select q.* into quiz from public.instructions i join public.task_quizzes q on q.id = i.quiz_id
    where i.id::text = p_instruction_id and q.id = p_quiz_id and q.removed_at is null
      and q.transport_mode = i.transport_mode::text for share of i, q;
  if not found or p_attempt_id is null or not public.instruction_quiz_is_driver(auth.uid(), quiz.transport_mode)
    then raise exception 'quiz_unavailable' using errcode = '42501'; end if;

  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text, 25921));
  question_count := jsonb_array_length(quiz.questions);
  correct_count := public.instruction_quiz_grade(quiz.questions, p_answers);
  insert into public.instruction_quiz_completions
    (id, driver_id, instruction_id, transport_mode, quiz_id, completed_at, source, score, recorded_by)
  values (p_attempt_id, auth.uid(), p_instruction_id, quiz.transport_mode, quiz.id, clock_timestamp(),
    'self', correct_count || '/' || question_count, auth.uid())
  on conflict (id) do nothing;
  select * into strict result from public.instruction_quiz_completions where id = p_attempt_id
    and driver_id = auth.uid() and instruction_id = p_instruction_id and quiz_id = quiz.id and source = 'self';
  return jsonb_build_object('submitted_at', result.completed_at, 'score', result.score);
end;
$$;

create function public.instruction_quiz_record(p_mode text, p_instruction_id text, p_driver_id uuid,
    p_completed_on date, p_score text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  instruction public.instructions;
  local_today date := timezone('Europe/Vilnius', statement_timestamp())::date;
begin
  if not public.task_quiz_can_manage(p_mode) or not public.instruction_quiz_is_driver(p_driver_id, p_mode)
    then raise exception 'quiz_forbidden' using errcode = '42501'; end if;
  select * into instruction from public.instructions where id::text = p_instruction_id
    and transport_mode::text = p_mode for share;
  if not found or (instruction.quiz_id is null and nullif(btrim(instruction.test_url), '') is null)
    or p_completed_on is null or p_completed_on > local_today or p_completed_on < date '2000-01-01'
    or length(p_score) > 40 then raise exception 'quiz_invalid'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_driver_id::text, 25921));
  insert into public.instruction_quiz_completions
    (driver_id, instruction_id, transport_mode, quiz_id, test_url, completed_at, source, score, recorded_by)
  values (p_driver_id, p_instruction_id, p_mode, instruction.quiz_id, nullif(btrim(instruction.test_url), ''),
    p_completed_on::timestamp at time zone 'Europe/Vilnius', 'verified', nullif(btrim(p_score), ''), auth.uid());
end;
$$;

create function public.instruction_quiz_latest(p_driver_id uuid, p_instruction_id text, p_quiz_id uuid, p_url text)
returns timestamptz language sql stable set search_path = '' as $$
  with recursive ancestors(id, replaces_quiz_id) as (
    select q.id, q.replaces_quiz_id from public.task_quizzes q where q.id = p_quiz_id
    union
    select q.id, q.replaces_quiz_id from ancestors a join public.task_quizzes q on q.id = a.replaces_quiz_id
  ), versions(id) as (
    select id from ancestors where replaces_quiz_id is null
    union
    select q.id from versions v join public.task_quizzes q on q.replaces_quiz_id = v.id
  )
  select max(completed_at) from (
    select c.completed_at from public.instruction_quiz_completions c where c.driver_id = p_driver_id
      and (c.quiz_id in (select id from versions) or
        (p_quiz_id is null and c.instruction_id = p_instruction_id and c.test_url = p_url))
    union all
    select r.submitted_at from public.tasks t join public.task_quiz_results r on r.task_id = t.id
      where t.driver_id = p_driver_id and t.quiz_id in (select id from versions)
    union all
    select tr.completed_at from public.training_register tr join public.tasks t on t.id = tr.task_id
      where p_quiz_id is null and p_url is not null and tr.driver_id = p_driver_id
        and tr.instruction_id::text = p_instruction_id and tr.completion_type = 'test'
        and t.quiz_id is null and t.status = 'done'
  ) results
$$;

create function public.instruction_quiz_skip_task()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  instruction public.instructions;
  driver_name text;
  completed_at timestamptz;
  link text;
  cutoff timestamp := (timezone('Europe/Vilnius', statement_timestamp())::date - interval '10 months');
begin
  if tg_op = 'UPDATE' then
    if new.quiz_skip_override_id is distinct from old.quiz_skip_override_id
      then raise exception 'quiz_forbidden' using errcode = '42501'; end if;
    return new;
  end if;
  if new.task_type is distinct from 'standard' or new.status is distinct from 'pending'
    or new.driver_id is null or new.instruction_id is null then
    if new.quiz_skip_override_id is not null then raise exception 'quiz_invalid'; end if;
    return new;
  end if;
  if new.created_by is distinct from auth.uid() or not public.task_quiz_can_manage(new.transport_mode::text)
    or not public.instruction_quiz_is_driver(new.driver_id, new.transport_mode::text) then
    if new.quiz_skip_override_id is not null then raise exception 'quiz_forbidden' using errcode = '42501'; end if;
    return new;
  end if;
  select * into instruction from public.instructions where id = new.instruction_id
    and transport_mode::text = new.transport_mode::text;
  if new.quiz_skip_override_id is not null then
    update public.instruction_quiz_skips s set assigned_at = clock_timestamp(), assigned_by = auth.uid()
      where s.id = new.quiz_skip_override_id and s.assigned_at is null and s.driver_id = new.driver_id
        and s.instruction_id = new.instruction_id::text and s.transport_mode = new.transport_mode::text;
    if not found or instruction.id is null then raise exception 'quiz_override_unavailable'; end if;
    return new;
  end if;
  if not found then return new; end if;
  link := nullif(btrim(instruction.test_url), '');
  if new.quiz_id is null and link is null then return new; end if;
  perform pg_advisory_xact_lock(hashtextextended(new.driver_id::text, 25921));
  completed_at := public.instruction_quiz_latest(new.driver_id, new.instruction_id::text, new.quiz_id, link);
  if completed_at is null or completed_at < (cutoff at time zone 'Europe/Vilnius') then return new; end if;
  select coalesce(nullif(btrim(p.full_name), ''), p.email, p.id::text) into strict driver_name
    from public.profiles p where p.id = new.driver_id;
  insert into public.instruction_quiz_skips
    (transport_mode, driver_id, driver_name, instruction_id, instruction_title, quiz_id, task_title,
      task_description, completed_at, requested_by)
  values (new.transport_mode::text, new.driver_id, driver_name, new.instruction_id::text, instruction.title,
    new.quiz_id, new.title, new.description, completed_at, auth.uid());
  return null;
end;
$$;

-- Runs after the linked quiz is filled in and the normal task guards have validated the assignment.
create trigger zz_instruction_quiz_skip before insert or update of quiz_skip_override_id on public.tasks
  for each row execute function public.instruction_quiz_skip_task();

create function public.instruction_quiz_force_assignment(p_skip_id uuid, p_mode text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  skipped public.instruction_quiz_skips;
  instruction public.instructions;
  assignment public.tasks;
  chosen_quiz uuid;
  new_task_id uuid;
begin
  if not public.task_quiz_can_manage(p_mode) then raise exception 'quiz_forbidden' using errcode = '42501'; end if;
  select * into skipped from public.instruction_quiz_skips
    where id = p_skip_id and transport_mode = p_mode for update;
  if not found then raise exception 'quiz_override_unavailable'; end if;
  if skipped.assigned_at is not null then
    select id into new_task_id from public.tasks where quiz_skip_override_id = p_skip_id;
    return new_task_id;
  end if;
  select * into instruction from public.instructions where id::text = skipped.instruction_id
    and transport_mode::text = p_mode;
  if not found or not public.instruction_quiz_is_driver(skipped.driver_id, p_mode)
    then raise exception 'quiz_override_unavailable'; end if;
  chosen_quiz := instruction.quiz_id;
  if chosen_quiz is null and nullif(btrim(instruction.test_url), '') is null then
    select q.id into chosen_quiz from public.task_quizzes q where q.id = skipped.quiz_id
      and q.transport_mode = p_mode and q.removed_at is null;
    if chosen_quiz is null then raise exception 'quiz_override_unavailable'; end if;
  end if;
  assignment.transport_mode := p_mode;
  insert into public.tasks (title, description, status, driver_id, instruction_id, task_type, transport_mode,
    created_by, created_at, quiz_id, quiz_skip_override_id)
  values (skipped.task_title, skipped.task_description, 'pending', skipped.driver_id, instruction.id, 'standard',
    assignment.transport_mode, auth.uid(), clock_timestamp(), chosen_quiz, skipped.id)
  returning id into strict new_task_id;
  return new_task_id;
end;
$$;

create function public.instruction_quiz_skip_list(p_mode text)
returns table (id uuid, driver_name text, instruction_title text, task_title text, completed_at timestamptz,
  skipped_at timestamptz, assigned_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select s.id, s.driver_name, s.instruction_title, s.task_title, s.completed_at, s.skipped_at, s.assigned_at
  from public.instruction_quiz_skips s
  where s.transport_mode = p_mode and public.task_quiz_can_manage(p_mode)
  order by s.skipped_at desc, s.id desc
$$;

create function public.instruction_quiz_result_list(p_mode text)
returns table (driver_name text, quiz_title text, submitted_at timestamptz, score text, source text)
language sql stable security definer set search_path = '' as $$
  select items.driver_name, items.quiz_title, items.submitted_at, items.score, items.source
  from (
    select 'task:' || r.task_id as entry, r.driver_name, r.quiz_title, r.submitted_at,
      r.correct_count || '/' || r.question_count as score, 'task' as source from public.task_quiz_register(p_mode) r
    union all
    select 'record:' || c.id, coalesce(nullif(btrim(p.full_name), ''), p.email, c.driver_id::text),
      coalesce(q.title, i.title, c.instruction_id), c.completed_at, c.score, c.source
    from public.instruction_quiz_completions c left join public.profiles p on p.id = c.driver_id
    left join public.task_quizzes q on q.id = c.quiz_id left join public.instructions i on i.id::text = c.instruction_id
    where c.transport_mode = p_mode
    union all
    select 'external:' || t.id, coalesce(nullif(btrim(p.full_name), ''), p.email, t.driver_id::text),
      i.title, tr.completed_at, tr.score::text, 'external'
    from public.training_register tr join public.tasks t on t.id = tr.task_id
    join public.instructions i on i.id = t.instruction_id left join public.profiles p on p.id = t.driver_id
    where tr.completion_type = 'test' and t.status = 'done' and t.quiz_id is null and t.transport_mode::text = p_mode
  ) items
  where public.task_quiz_can_manage(p_mode)
  order by items.submitted_at desc, items.entry desc
$$;

revoke all on function public.instruction_quiz_is_driver(uuid,text), public.instruction_quiz_grade(jsonb,jsonb),
  public.instruction_quiz_latest(uuid,text,uuid,text), public.instruction_quiz_skip_task(),
  public.instruction_quiz_open(text), public.instruction_quiz_submit(text,uuid,uuid,jsonb),
  public.instruction_quiz_record(text,text,uuid,date,text), public.instruction_quiz_force_assignment(uuid,text),
  public.instruction_quiz_skip_list(text), public.instruction_quiz_result_list(text)
  from public, anon, authenticated;
grant execute on function public.instruction_quiz_open(text), public.instruction_quiz_submit(text,uuid,uuid,jsonb),
  public.instruction_quiz_record(text,text,uuid,date,text), public.instruction_quiz_force_assignment(uuid,text),
  public.instruction_quiz_skip_list(text), public.instruction_quiz_result_list(text) to authenticated;

notify pgrst, 'reload schema';
commit;
