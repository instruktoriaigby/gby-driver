begin;

alter table public.task_quiz_results add column answers jsonb
  check (answers is null or (jsonb_typeof(answers) = 'array' and jsonb_array_length(answers) = question_count));

do $$
declare
  definition text := pg_get_functiondef('public.task_quiz_submit(uuid,jsonb)'::regprocedure);
  columns constant text := '(task_id, driver_name, submitted_at, correct_count, question_count)';
  values_clause constant text := 'values (assignment.id, participant, completed_time, score, position)';
begin
  if strpos(definition, columns) = 0 or strpos(definition, values_clause) = 0 then
    raise exception 'quiz_submit_source_changed';
  end if;
  execute replace(replace(definition, columns, '(task_id, driver_name, submitted_at, correct_count, question_count, answers)'),
    values_clause, 'values (assignment.id, participant, completed_time, score, position, p_answers)');
end;
$$;

create or replace function public.task_quiz_open(p_task_id uuid)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('title', q.title, 'result', to_jsonb(r),
    'can_submit', t.driver_id = auth.uid() and t.status = 'pending' and r.task_id is null,
    'questions', (select jsonb_agg(
      jsonb_build_object('text', item.value->'text', 'kind', item.value->'kind',
        'options', item.value->'options', 'image', item.value->'image')
      || case when r.task_id is not null or (t.driver_id is distinct from auth.uid() and scope.can_manage)
        then jsonb_build_object('correct', item.value->'correct') else '{}'::jsonb end
      order by item.ordinality)
      from jsonb_array_elements(q.questions) with ordinality item))
  from public.tasks t join public.task_quizzes q on q.id = t.quiz_id
  left join public.task_quiz_results r on r.task_id = t.id
  cross join lateral (select public.task_quiz_can_manage(q.transport_mode) as can_manage) scope
  where t.id = p_task_id and (scope.can_manage or exists (
    select from public.profiles p where p.id = auth.uid() and p.id = t.driver_id and p.is_active is distinct from false
  ))
$$;

notify pgrst, 'reload schema';
commit;
