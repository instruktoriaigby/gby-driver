begin;

create index task_quizzes_questions_containment on public.task_quizzes using gin (questions jsonb_path_ops);

-- A saved image can belong to multiple versions of the same or another test.
create or replace function public.task_quiz_can_view_image(p_name text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select from public.task_quizzes q
    where q.questions @> jsonb_build_array(jsonb_build_object('image', p_name))
      and (public.task_quiz_can_manage(q.transport_mode) or exists (
        select from public.tasks t join public.profiles p on p.id = t.driver_id
        where t.quiz_id = q.id and t.driver_id = auth.uid() and p.is_active is distinct from false
      ))
  )
$$;

create or replace function public.task_quiz_can_remove_image(p_name text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select not exists (
    select from public.task_quizzes q
    where q.questions @> jsonb_build_array(jsonb_build_object('image', p_name))
  )
$$;

do $$
declare
  definition text := pg_get_functiondef('public.task_create_quiz(uuid,text,text,jsonb)'::regprocedure);
  image_check constant text := $anchor$and o.owner_id = auth.uid()::text and (storage.foldername(o.name))[2] = p_id::text$anchor$;
begin
  if strpos(definition, image_check) = 0 then raise exception 'quiz_image_source_changed'; end if;
  execute replace(definition, image_check, $replacement$
    and ((o.owner_id = auth.uid()::text and (storage.foldername(o.name))[2] = p_id::text)
      or exists (
        select from public.task_quizzes source_quiz
        where source_quiz.questions @> jsonb_build_array(jsonb_build_object('image', o.name))
          and public.task_quiz_can_manage(source_quiz.transport_mode)
      ))
  $replacement$);
end;
$$;

create function public.task_transfer_quiz(p_quiz_id uuid, p_id uuid, p_source_mode text, p_target_mode text, p_move boolean)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  source_quiz public.task_quizzes;
  destination public.task_quizzes;
begin
  if not public.task_quiz_can_manage(p_source_mode) or not public.task_quiz_can_manage(p_target_mode) then
    raise exception 'quiz_forbidden' using errcode = '42501';
  end if;
  if p_id is null or p_move is null or p_source_mode is null or p_target_mode is null
    or p_source_mode not in ('truck', 'car_transporter') or p_target_mode not in ('truck', 'car_transporter')
    or p_source_mode = p_target_mode then raise exception 'quiz_invalid'; end if;

  select * into source_quiz from public.task_quizzes where id = p_quiz_id and transport_mode = p_source_mode for update;
  if not found then raise exception 'quiz_unavailable'; end if;
  select * into destination from public.task_quizzes where id = p_id;
  if found then
    if destination.replaces_quiz_id = p_quiz_id and destination.transport_mode = p_target_mode
      and destination.created_by = auth.uid() then return p_id; end if;
    raise exception 'quiz_invalid';
  end if;
  if source_quiz.removed_at is not null then raise exception 'quiz_unavailable'; end if;
  if p_move and exists (select from public.instructions where quiz_id = p_quiz_id) then
    raise exception 'quiz_used_by_instruction';
  end if;

  perform public.task_create_quiz(p_id, source_quiz.title, p_target_mode, source_quiz.questions);
  select * into strict destination from public.task_quizzes where id = p_id for update;
  if (destination.title, destination.transport_mode, destination.created_by, destination.questions, destination.replaces_quiz_id)
    is distinct from (source_quiz.title, p_target_mode, auth.uid(), source_quiz.questions, null::uuid)
  then raise exception 'quiz_invalid'; end if;
  update public.task_quizzes set replaces_quiz_id = p_quiz_id where id = p_id;
  if p_move then update public.task_quizzes set removed_at = clock_timestamp() where id = p_quiz_id; end if;
  return p_id;
end;
$$;

revoke all on function public.task_transfer_quiz(uuid,uuid,text,text,boolean) from public, anon, authenticated;
grant execute on function public.task_transfer_quiz(uuid,uuid,text,text,boolean) to authenticated;

notify pgrst, 'reload schema';
commit;
