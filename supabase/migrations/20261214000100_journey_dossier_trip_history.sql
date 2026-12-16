begin;

do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure
  );
  first_trip constant text := $field$'first_journey', (select min(first_day) from driver_trips where first_day <= last_day),$field$;
  trip_history constant text := $field$
    'journey_history', coalesce((
      select jsonb_agg(jsonb_build_object(
        'started_on', j.first_day,
        'ended_on', case when j.ended_at is not null then j.last_trip_day end,
        'truck_number', j.truck_number
      ) order by j.started_at desc, j.id desc)
      from driver_trips j
      where j.first_day <= today
    ), '[]'::jsonb),$field$;
begin
  if strpos(definition, trip_history) = 0 then
    if strpos(definition, first_trip) = 0 then
      raise exception 'journey_dossier_trip_history_source_not_found';
    end if;
    execute replace(definition, first_trip, first_trip || trip_history);
  end if;
end;
$$;

notify pgrst, 'reload schema';
commit;
