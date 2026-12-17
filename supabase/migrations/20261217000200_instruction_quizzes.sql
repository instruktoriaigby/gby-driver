begin;

alter table public.instructions add column quiz_id uuid references public.task_quizzes(id),
  add constraint instruction_one_test check (quiz_id is null or nullif(btrim(test_url), '') is null);
create index instructions_quiz_id on public.instructions (quiz_id) where quiz_id is not null;

create function public.instruction_quiz_guard()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if new.quiz_id is not null and not exists (
    select from public.task_quizzes q where q.id = new.quiz_id
      and q.transport_mode = new.transport_mode::text and q.removed_at is null for share
  ) then raise exception 'instruction_quiz_unavailable'; end if;
  return new;
end;
$$;
create trigger instruction_quiz_guard before insert or update of quiz_id, transport_mode on public.instructions
  for each row execute function public.instruction_quiz_guard();

create function public.task_instruction_quiz_default()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare instruction public.instructions;
begin
  if new.task_type is distinct from 'standard' or new.instruction_id is null then return new; end if;
  select * into instruction from public.instructions
    where id = new.instruction_id and transport_mode::text = new.transport_mode::text;
  if instruction.quiz_id is not null then
    if new.quiz_id is not null and new.quiz_id <> instruction.quiz_id then
      raise exception 'instruction_one_test';
    end if;
    new.quiz_id := instruction.quiz_id;
  elsif new.quiz_id is not null and nullif(btrim(instruction.test_url), '') is not null then
    raise exception 'instruction_one_test';
  end if;
  return new;
end;
$$;
-- Runs before task_quiz_guard_task, which enforces submission before completion.
create trigger task_instruction_quiz_default before insert on public.tasks
  for each row execute function public.task_instruction_quiz_default();

create function public.sync_instruction_quiz()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if new.replaces_quiz_id is not null and old.replaces_quiz_id is distinct from new.replaces_quiz_id then
    update public.instructions set quiz_id = new.id
      where quiz_id = new.replaces_quiz_id and transport_mode::text = new.transport_mode;
  end if;
  if old.removed_at is null and new.removed_at is not null
    and exists (select from public.instructions where quiz_id = new.id)
  then raise exception 'quiz_used_by_instruction'; end if;
  return new;
end;
$$;
create trigger sync_instruction_quiz after update of replaces_quiz_id, removed_at on public.task_quizzes
  for each row execute function public.sync_instruction_quiz();

revoke all on function public.instruction_quiz_guard(), public.task_instruction_quiz_default(),
  public.sync_instruction_quiz() from public, anon, authenticated;

notify pgrst, 'reload schema';
commit;
