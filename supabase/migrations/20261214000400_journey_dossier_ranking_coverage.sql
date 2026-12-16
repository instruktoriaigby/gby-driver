begin;

do $$
declare
  rating text := pg_get_functiondef(
    'public.journey_driver_rating_data(date,text,integer,text[])'::regprocedure
  );
  dossier text := pg_get_functiondef(
    'public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure
  );
  trip_score_field constant text := $sql$'trip_scores', case when ':dossier-trip-scores' = any (p_subject_keys) then ($sql$;
  coverage_field constant text := $sql$'fleet_comparison', case when ':dossier-trip-scores' = any (p_subject_keys) then
        jsonb_build_object(
          'ranked_count', (select count(*) from ranked peer where peer.score is not null),
          'tied_count', (select count(*) from ranked peer where peer.place = r.place)
        )
      end,
      $sql$;
  trip_place constant text := $sql$(r.rating->>'place')::integer as fleet_place$sql$;
  trip_coverage constant text := $sql$(r.rating->>'place')::integer as fleet_place,
      (r.rating->'fleet_comparison'->>'ranked_count')::integer as ranked_count,
      (r.rating->'fleet_comparison'->>'tied_count')::integer as tied_count$sql$;
  place_field constant text := $sql$'fleet_place', r.fleet_place$sql$;
  place_with_coverage constant text := $sql$'fleet_place', r.fleet_place,
        'ranked_count', r.ranked_count, 'tied_count', r.tied_count$sql$;
begin
  if strpos(rating, coverage_field) = 0 then
    if strpos(rating, trip_score_field) = 0 then
      raise exception 'journey_dossier_ranking_coverage_source_not_found';
    end if;
    execute replace(rating, trip_score_field, coverage_field || trip_score_field);
  end if;

  if strpos(dossier, place_with_coverage) = 0 then
    if strpos(dossier, trip_place) = 0 or strpos(dossier, place_field) = 0 then
      raise exception 'journey_dossier_ranking_coverage_fields_not_found';
    end if;
    dossier := replace(dossier, trip_place, trip_coverage);
    dossier := replace(dossier, place_field, place_with_coverage);
    execute replace(dossier, $sql$- 'trip_scores')$sql$, $sql$- 'trip_scores' - 'fleet_comparison')$sql$);
  end if;
end;
$$;

notify pgrst, 'reload schema';
commit;
