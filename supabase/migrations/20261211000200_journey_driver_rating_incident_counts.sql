begin;

do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_driver_rating_data(date,text,integer,text[])'::regprocedure
  );
  personal_incidents constant text := $fields$'incidents', r.incidents,$fields$;
  personal_incident_counts constant text := personal_incidents || $fields$
        'traffic_accident_count', r.traffic_accident_count, 'cargo_damage_count', r.cargo_damage_count,$fields$;
begin
  if strpos(definition, personal_incident_counts) = 0 then
    if strpos(definition, personal_incidents) = 0 then
      raise exception 'journey_rating_personal_incident_fields_not_found';
    end if;
    execute replace(definition, personal_incidents, personal_incident_counts);
  end if;
end;
$$;

notify pgrst, 'reload schema';
commit;
