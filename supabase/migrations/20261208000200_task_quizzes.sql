begin;

create table public.task_quizzes (
  id uuid primary key,
  title text not null check (char_length(btrim(title)) between 1 and 150),
  transport_mode text not null check (transport_mode in ('car_transporter', 'truck')),
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  questions jsonb not null
);

alter table public.tasks add column quiz_id uuid references public.task_quizzes(id);
create index tasks_quiz_driver on public.tasks (quiz_id, driver_id) where quiz_id is not null;

create table public.task_quiz_results (
  task_id uuid primary key references public.tasks(id) on delete cascade,
  driver_name text not null,
  submitted_at timestamptz not null,
  correct_count integer not null,
  question_count integer not null check (question_count between 1 and 30 and correct_count between 0 and question_count)
);

alter table public.task_quizzes enable row level security;
alter table public.task_quiz_results enable row level security;
revoke all on public.task_quizzes, public.task_quiz_results from public, anon, authenticated;

create function public.task_quiz_can_manage(p_mode text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select from public.profiles p where p.id = auth.uid() and p.is_active is distinct from false
      and (p.role::text = 'admin' or (p_mode = 'car_transporter' and p.role::text = 'instructor')
        or (p_mode = 'truck' and p.role::text = 'truck_instructor'))
  )
$$;

create function public.task_quiz_can_view_image(p_name text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select from public.task_quizzes q
    where q.id::text = split_part(p_name, '/', 2)
      and exists (select from jsonb_array_elements(q.questions) item where item->>'image' = p_name)
      and (public.task_quiz_can_manage(q.transport_mode) or exists (
        select from public.tasks t join public.profiles p on p.id = t.driver_id
        where t.quiz_id = q.id and t.driver_id = auth.uid() and p.is_active is distinct from false
      ))
  )
$$;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('task-quiz-images', 'task-quiz-images', false, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;

create policy task_quiz_images_insert on storage.objects for insert to authenticated
with check (
  bucket_id = 'task-quiz-images' and (storage.foldername(name))[1] = auth.uid()::text
  and (public.task_quiz_can_manage('truck') or public.task_quiz_can_manage('car_transporter'))
);
create policy task_quiz_images_read on storage.objects for select to authenticated
using (
  bucket_id = 'task-quiz-images' and (owner_id = auth.uid()::text or public.task_quiz_can_view_image(name))
);

create function public.task_quiz_can_remove_image(p_name text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select not exists (
    select from public.task_quizzes q, jsonb_array_elements(q.questions) item
    where q.id::text = split_part(p_name, '/', 2) and item->>'image' = p_name
  )
$$;

create policy task_quiz_images_remove_unused on storage.objects for delete to authenticated
using (bucket_id = 'task-quiz-images' and owner_id = auth.uid()::text and public.task_quiz_can_remove_image(name));

create function public.task_create_quiz(p_id uuid, p_title text, p_mode text, p_questions jsonb)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  question jsonb;
  option_count integer;
  image_path text;
  key_count integer;
begin
  if not public.task_quiz_can_manage(p_mode) then raise exception 'quiz_forbidden' using errcode = '42501'; end if;
  if p_id is null or p_mode is null or p_mode not in ('truck', 'car_transporter')
    or p_title is null or char_length(btrim(p_title)) not between 1 and 150
    or jsonb_typeof(p_questions) is distinct from 'array' then raise exception 'quiz_invalid'; end if;
  if jsonb_array_length(p_questions) not between 1 and 30 then raise exception 'quiz_invalid'; end if;
  if exists (select from public.task_quizzes where id = p_id and created_by = auth.uid()) then return p_id; end if;
  for question in select value from jsonb_array_elements(p_questions) loop
    if jsonb_typeof(question->'text') is distinct from 'string' or char_length(btrim(question->>'text')) not between 1 and 600
      or coalesce(question->>'kind', '') not in ('single','multiple')
      or jsonb_typeof(question->'options') is distinct from 'array'
      or jsonb_typeof(question->'correct') is distinct from 'array' then raise exception 'quiz_invalid'; end if;
    option_count := jsonb_array_length(question->'options');
    key_count := jsonb_array_length(question->'correct');
    if option_count not between 2 and 10
      or (question->>'kind' = 'single' and key_count <> 1)
      or (question->>'kind' = 'multiple' and key_count not between 2 and option_count)
      or exists (select from jsonb_array_elements(question->'options') o
        where jsonb_typeof(o.value) <> 'string' or char_length(btrim(o.value #>> '{}')) not between 1 and 300)
      or exists (select from jsonb_array_elements(question->'correct') o
        where jsonb_typeof(o.value) <> 'number' or (o.value #>> '{}') !~ '^[0-9]$'
          or (o.value #>> '{}')::numeric >= option_count)
      or (select count(distinct value) from jsonb_array_elements(question->'correct')) <> key_count
      then raise exception 'quiz_invalid'; end if;
    image_path := question->>'image';
    if image_path is not null and (not exists (
      select from storage.objects o where o.bucket_id = 'task-quiz-images' and o.name = image_path
        and o.owner_id = auth.uid()::text and (storage.foldername(o.name))[2] = p_id::text
    )) then raise exception 'quiz_image_invalid'; end if;
  end loop;
  insert into public.task_quizzes (id, title, transport_mode, created_by, questions)
  values (p_id, btrim(p_title), p_mode, auth.uid(), p_questions);
  return p_id;
end;
$$;

create function public.task_quiz_list(p_mode text)
returns table (id uuid, title text, question_count integer)
language sql stable security definer set search_path = ''
as $$
  select q.id, q.title, jsonb_array_length(q.questions)
  from public.task_quizzes q
  where q.transport_mode = p_mode and public.task_quiz_can_manage(p_mode)
  order by q.created_at desc, q.id desc
$$;

create function public.task_quiz_guard_task()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  completion public.task_quiz_results;
begin
  if tg_op = 'UPDATE' and old.quiz_id is not null
    and (new.quiz_id, new.driver_id, new.instruction_id, new.transport_mode)
      is distinct from (old.quiz_id, old.driver_id, old.instruction_id, old.transport_mode)
    then raise exception 'quiz_forbidden' using errcode = '42501'; end if;
  if new.quiz_id is null then return new; end if;
  if tg_op = 'INSERT' or old.quiz_id is null then
    if new.task_type is distinct from 'standard' or new.driver_id is null or new.instruction_id is null
      or new.status is distinct from 'pending' or not public.task_quiz_can_manage(new.transport_mode::text)
      or not exists (select from public.task_quizzes q where q.id = new.quiz_id and q.transport_mode = new.transport_mode::text)
      then raise exception 'quiz_forbidden' using errcode = '42501'; end if;
  end if;
  select * into completion from public.task_quiz_results where task_id = new.id;
  if found then
    if new.status is distinct from 'done' or new.completion_type is distinct from 'test'
      or new.score is distinct from (completion.correct_count || '/' || completion.question_count)
      or new.test_submitted_at is distinct from completion.submitted_at
      then raise exception 'quiz_forbidden' using errcode = '42501'; end if;
  elsif new.status is distinct from 'pending' or new.test_submitted_at is not null
    or new.approved_at is not null or new.score is not null or new.completion_type is not null
    then raise exception 'quiz_forbidden' using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger task_quiz_guard_task before insert or update on public.tasks
for each row execute function public.task_quiz_guard_task();

create function public.task_quiz_guard_register()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and new.task_id is distinct from old.task_id
    and exists (select from public.tasks t where t.id = old.task_id and t.quiz_id is not null)
    then raise exception 'quiz_forbidden' using errcode = '42501'; end if;
  if exists (select from public.tasks t where t.id = new.task_id and t.quiz_id is not null)
    and not exists (
      select from public.task_quiz_results r join public.tasks t on t.id = r.task_id
      where r.task_id = new.task_id and t.driver_id = new.driver_id and t.instruction_id = new.instruction_id
        and new.completed_at = r.submitted_at and new.completion_type = 'test'
        and new.score = (r.correct_count || '/' || r.question_count) and new.approved_by is null
    ) then raise exception 'quiz_forbidden' using errcode = '42501'; end if;
  return new;
end;
$$;

create trigger task_quiz_guard_register before insert or update on public.training_register
for each row execute function public.task_quiz_guard_register();

create function public.task_quiz_open(p_task_id uuid)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('title', q.title, 'result', to_jsonb(r),
    'can_submit', t.driver_id = auth.uid() and t.status = 'pending',
    'questions', (select jsonb_agg(jsonb_build_object('text', item.value->'text', 'kind', item.value->'kind',
      'options', item.value->'options', 'image', item.value->'image') order by item.ordinality)
      from jsonb_array_elements(q.questions) with ordinality item))
  from public.tasks t join public.task_quizzes q on q.id = t.quiz_id
  left join public.task_quiz_results r on r.task_id = t.id
  where t.id = p_task_id and (public.task_quiz_can_manage(q.transport_mode) or exists (
    select from public.profiles p where p.id = auth.uid() and p.id = t.driver_id and p.is_active is distinct from false
  ))
$$;

create function public.task_quiz_submit(p_task_id uuid, p_answers jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  assignment public.tasks;
  quiz public.task_quizzes;
  result public.task_quiz_results;
  participant text;
  completed_time timestamptz := clock_timestamp();
  question jsonb;
  answer jsonb;
  score integer := 0;
  position integer := 0;
  score_text text;
begin
  select coalesce(nullif(btrim(p.full_name), ''), nullif(p.email, ''), p.id::text) into participant
  from public.profiles p where p.id = auth.uid() and p.is_active is distinct from false;
  select * into assignment from public.tasks where id = p_task_id and driver_id = auth.uid() and quiz_id is not null for update;
  if not found or participant is null then raise exception 'quiz_forbidden' using errcode = '42501'; end if;
  select * into result from public.task_quiz_results where task_id = assignment.id;
  if found then return to_jsonb(result); end if;
  select * into quiz from public.task_quizzes where id = assignment.quiz_id;
  if assignment.status is distinct from 'pending' or jsonb_typeof(p_answers) is distinct from 'array'
    then raise exception 'quiz_invalid'; end if;
  if jsonb_array_length(p_answers) <> jsonb_array_length(quiz.questions) then raise exception 'quiz_invalid'; end if;
  for question in select value from jsonb_array_elements(quiz.questions) loop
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

  insert into public.task_quiz_results (task_id, driver_name, submitted_at, correct_count, question_count)
  values (assignment.id, participant, completed_time, score, position) returning * into result;
  score_text := score || '/' || position;
  update public.tasks set status = 'done', test_submitted_at = completed_time, approved_at = completed_time,
    approved_by = null, completion_type = 'test', score = score_text, review_requested = false
  where id = assignment.id;
  insert into public.training_register (task_id, driver_id, instruction_id, completed_at, completion_type, score, approved_by)
  values (assignment.id, assignment.driver_id, assignment.instruction_id, completed_time, 'test', score_text, null)
  on conflict (task_id) do update set driver_id = excluded.driver_id, instruction_id = excluded.instruction_id,
    completed_at = excluded.completed_at, completion_type = 'test', score = excluded.score, approved_by = null;
  return to_jsonb(result);
end;
$$;

create function public.task_quiz_register(p_mode text)
returns table (task_id uuid, driver_name text, submitted_at timestamptz, quiz_title text, correct_count integer, question_count integer)
language sql stable security definer set search_path = ''
as $$
  select t.id, r.driver_name, r.submitted_at, q.title, r.correct_count, r.question_count
  from public.task_quiz_results r join public.tasks t on t.id = r.task_id
  join public.task_quizzes q on q.id = t.quiz_id
  where t.transport_mode::text = p_mode and public.task_quiz_can_manage(p_mode)
  order by r.submitted_at desc, t.id desc
$$;

revoke all on function public.task_quiz_can_manage(text), public.task_quiz_can_view_image(text),
  public.task_quiz_can_remove_image(text), public.task_create_quiz(uuid, text, text, jsonb), public.task_quiz_list(text),
  public.task_quiz_guard_task(), public.task_quiz_guard_register(), public.task_quiz_open(uuid),
  public.task_quiz_submit(uuid, jsonb), public.task_quiz_register(text)
  from public, anon, authenticated;
grant execute on function public.task_quiz_can_manage(text), public.task_quiz_can_view_image(text),
  public.task_quiz_can_remove_image(text), public.task_create_quiz(uuid, text, text, jsonb), public.task_quiz_list(text),
  public.task_quiz_open(uuid), public.task_quiz_submit(uuid, jsonb), public.task_quiz_register(text) to authenticated;

notify pgrst, 'reload schema';
commit;
