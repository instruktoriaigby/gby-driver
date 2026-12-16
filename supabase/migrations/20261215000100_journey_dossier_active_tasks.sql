begin;

do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure
  );
  staff_field constant text := $sql$'staff_view', not own_report$sql$;
  task_fields constant text := $sql$'active_tasks', case
      when not own_report and person.driver_key ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then
        coalesce((
          select jsonb_agg(jsonb_build_object(
            'title', t.title,
            'created_on', (t.created_at at time zone 'Europe/Vilnius')::date,
            'awaiting_approval', t.quiz_id is null
              and coalesce(t.task_type, 'standard') not in ('loading_scheme', 'truck_acceptance_review')
              and (coalesce(t.review_requested, false) or t.test_submitted_at is not null)
          ) order by t.created_at desc nulls last, t.id)
          from public.tasks t
          where t.driver_id = person.driver_key::uuid
            and t.transport_mode::text = any (modes)
            and t.status is distinct from 'done'
        ), '[]'::jsonb)
    end,
    'staff_view', not own_report$sql$;
begin
  if strpos(definition, task_fields) > 0 then
    return;
  end if;
  if strpos(definition, staff_field) = 0 then
    raise exception 'journey_dossier_active_tasks_field_not_found';
  end if;
  execute replace(definition, staff_field, task_fields);
end;
$$;

notify pgrst, 'reload schema';
commit;
