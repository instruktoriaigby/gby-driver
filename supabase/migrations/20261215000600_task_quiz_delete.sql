begin;

alter table public.task_quizzes add column removed_at timestamptz;

create function public.task_delete_quiz(p_quiz_id uuid, p_mode text)
returns boolean language plpgsql security definer set search_path = ''
as $$
begin
  if not public.task_quiz_can_manage(p_mode) then
    raise exception 'quiz_forbidden' using errcode = '42501';
  end if;
  update public.task_quizzes
  set removed_at = coalesce(removed_at, clock_timestamp())
  where id = p_quiz_id and transport_mode = p_mode;
  return found;
end;
$$;

create or replace function public.task_quiz_list(p_mode text)
returns table (id uuid, title text, question_count integer)
language sql stable security definer set search_path = ''
as $$
  select q.id, q.title, jsonb_array_length(q.questions)
  from public.task_quizzes q
  where q.transport_mode = p_mode and q.removed_at is null and public.task_quiz_can_manage(p_mode)
  order by q.created_at desc, q.id desc
$$;

create or replace function public.task_quiz_copy_source(p_quiz_id uuid, p_mode text)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('title', q.title, 'questions', q.questions)
  from public.task_quizzes q
  where q.id = p_quiz_id and q.transport_mode = p_mode and q.removed_at is null
    and public.task_quiz_can_manage(q.transport_mode)
$$;

do $$
declare
  definition text := pg_get_functiondef('public.task_quiz_guard_task()'::regprocedure);
  assignment_check constant text := 'q.id = new.quiz_id and q.transport_mode = new.transport_mode::text)';
begin
  if strpos(definition, assignment_check) = 0 then
    raise exception 'task_quiz_assignment_guard_not_found';
  end if;
  execute replace(definition, assignment_check,
    'q.id = new.quiz_id and q.transport_mode = new.transport_mode::text and q.removed_at is null for share)');
end;
$$;

revoke all on function public.task_delete_quiz(uuid,text) from public, anon, authenticated;
grant execute on function public.task_delete_quiz(uuid,text) to authenticated;

notify pgrst, 'reload schema';
commit;
