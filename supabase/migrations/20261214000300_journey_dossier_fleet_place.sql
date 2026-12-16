begin;

do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure
  );
  trip_score constant text := $sql$select j.id, (r.rating->'trip_scores'->>j.id::text)::numeric as score$sql$;
  trip_and_monthly_ranking constant text := $sql$select j.id, (r.rating->'trip_scores'->>j.id::text)::numeric as score,
      r.mode, (r.rating->>'score')::numeric as monthly_score, (r.rating->>'place')::integer as fleet_place$sql$;
  trip_fields constant text := $sql$'score', r.score
      ) order by j.started_at desc, j.id desc)$sql$;
  ranking_fields constant text := $sql$'score', r.score,
        'mode', r.mode, 'monthly_score', r.monthly_score, 'fleet_place', r.fleet_place
      ) order by j.started_at desc, j.id desc)$sql$;
begin
  if strpos(definition, ranking_fields) = 0 then
    if strpos(definition, trip_score) = 0 or strpos(definition, trip_fields) = 0 then
      raise exception 'journey_dossier_fleet_place_source_not_found';
    end if;
    execute replace(replace(definition, trip_score, trip_and_monthly_ranking), trip_fields, ranking_fields);
  end if;
end;
$$;

notify pgrst, 'reload schema';
commit;
