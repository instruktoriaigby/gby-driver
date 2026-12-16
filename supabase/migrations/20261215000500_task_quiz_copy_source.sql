begin;

create function public.task_quiz_copy_source(p_quiz_id uuid, p_mode text)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('title', q.title, 'questions', q.questions)
  from public.task_quizzes q
  where q.id = p_quiz_id and q.transport_mode = p_mode
    and public.task_quiz_can_manage(q.transport_mode)
$$;

revoke all on function public.task_quiz_copy_source(uuid,text) from public, anon, authenticated;
grant execute on function public.task_quiz_copy_source(uuid,text) to authenticated;

notify pgrst, 'reload schema';
commit;
