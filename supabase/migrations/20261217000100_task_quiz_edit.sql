begin;

alter table public.task_quizzes add column replaces_quiz_id uuid references public.task_quizzes(id);

create function public.task_replace_quiz(p_quiz_id uuid, p_id uuid, p_title text, p_mode text, p_questions jsonb)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  original public.task_quizzes;
  replacement public.task_quizzes;
begin
  if not public.task_quiz_can_manage(p_mode) then raise exception 'quiz_forbidden' using errcode = '42501'; end if;
  if p_id is null or p_id = p_quiz_id then raise exception 'quiz_invalid'; end if;

  select * into original from public.task_quizzes where id = p_quiz_id and transport_mode = p_mode for update;
  if not found then raise exception 'quiz_unavailable'; end if;
  if original.removed_at is not null then
    if exists (select from public.task_quizzes where id = p_id and replaces_quiz_id = p_quiz_id
      and transport_mode = p_mode and created_by = auth.uid()) then return p_id; end if;
    raise exception 'quiz_unavailable';
  end if;
  if exists (select from public.task_quizzes where id = p_id) then raise exception 'quiz_invalid'; end if;

  perform public.task_create_quiz(p_id, p_title, p_mode, p_questions);
  select * into strict replacement from public.task_quizzes where id = p_id for update;
  if (replacement.title, replacement.transport_mode, replacement.created_by, replacement.questions, replacement.replaces_quiz_id)
    is distinct from (btrim(p_title), p_mode, auth.uid(), p_questions, null::uuid)
  then raise exception 'quiz_invalid'; end if;
  update public.task_quizzes set replaces_quiz_id = p_quiz_id where id = p_id;
  update public.task_quizzes set removed_at = clock_timestamp() where id = p_quiz_id;
  return p_id;
end;
$$;

revoke all on function public.task_replace_quiz(uuid,uuid,text,text,jsonb) from public, anon, authenticated;
grant execute on function public.task_replace_quiz(uuid,uuid,text,text,jsonb) to authenticated;

notify pgrst, 'reload schema';
commit;
