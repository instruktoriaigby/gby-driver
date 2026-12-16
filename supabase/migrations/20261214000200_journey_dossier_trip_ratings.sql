begin;

do $$
declare
  rating text := pg_get_functiondef(
    'public.journey_driver_rating_data(date,text,integer,text[])'::regprocedure
  );
  dossier text := pg_get_functiondef(
    'public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure
  );
  original_dossier text := dossier;
  subject_fields constant text := $sql$select jsonb_build_object('score', r.score, 'place', r.place,$sql$;
  subject_trip_scores constant text := $sql$select jsonb_build_object('score', r.score, 'place', r.place,
      'trip_scores', case when ':dossier-trip-scores' = any (p_subject_keys) then (
        select jsonb_object_agg(t.id::text, t.score order by array_position(p_subject_keys, t.driver_key) desc)
        from scored_trips t where t.driver_key = any (p_subject_keys)
      ) end,$sql$;
  annual_months constant text := $sql$where j.ended_at >= (year_start::timestamp at time zone 'Europe/Vilnius')
      and j.ended_at < ((last_day + 1)::timestamp at time zone 'Europe/Vilnius')
      and (not own_report or p.driver_id = auth.uid())
    group by 1, p.mode, s.driver_key
  ), rating_history as ($sql$;
  all_months constant text := $sql$where j.ended_at < ((today + 1)::timestamp at time zone 'Europe/Vilnius')
      and (not own_report or p.driver_id = auth.uid())
    group by 1, p.mode, s.driver_key
  ), rating_history as materialized ($sql$;
  annual_history constant text := $sql$order by r.month desc, r.mode) from rating_history r), '[]'::jsonb),$sql$;
  filtered_annual_history constant text := $sql$order by r.month desc, r.mode) from rating_history r
      where r.month between year_start and last_day), '[]'::jsonb),$sql$;
  rating_keys constant text := $sql$array[m.driver_key] || coalesce(m.historical_keys, '{}'::text[])) as rating$sql$;
  rating_keys_with_trip_scores constant text := $sql$array[m.driver_key] || coalesce(m.historical_keys, '{}'::text[])
        || array[':dossier-trip-scores']) as rating$sql$;
  work_days constant text := $sql$  ), work_days as ($sql$;
  trip_ratings constant text := $sql$  ), trip_ratings as (
    select j.id, (r.rating->'trip_scores'->>j.id::text)::numeric as score
    from driver_trips j join public.journey_sheets sheet using (id)
    join rating_history r on r.month = date_trunc('month', j.last_trip_day::timestamp)::date
      and r.mode = public.journey_approval_mode(sheet)
    where j.ended_at is not null
  ), work_days as ($sql$;
  trip_fields constant text := $sql$'truck_number', j.truck_number
      ) order by j.started_at desc, j.id desc)
      from driver_trips j$sql$;
  trip_score_fields constant text := $sql$'truck_number', j.truck_number,
        'score', r.score
      ) order by j.started_at desc, j.id desc)
      from driver_trips j left join trip_ratings r using (id)$sql$;
  eco_average_pattern constant text := $pattern$'eco_average', \(select round\(avg\(report_eco_score\)::numeric, 2\) from driver_trips[[:space:]]+where ended_at is not null and last_trip_day between[[:space:]]+(recent_start|\(last_day \+ 1 - interval '6 months'\)::date) and last_day\),$pattern$;
  recent_averages constant text := $sql$'eco_average', (select round(avg(report_eco_score)::numeric, 2) from driver_trips
      where ended_at is not null and report_eco_score between 0 and 100
        and last_trip_day between (last_day + 1 - interval '6 months')::date and last_day),
    'trip_rating_average', (select round(avg(r.score), 2)
      from driver_trips j join trip_ratings r using (id)
      where j.last_trip_day between (last_day + 1 - interval '6 months')::date and last_day),$sql$;
begin
  if strpos(rating, subject_trip_scores) = 0 then
    if strpos(rating, subject_fields) = 0 or strpos(rating, 'scored_trips as') = 0 then
      raise exception 'journey_dossier_trip_rating_source_not_found';
    end if;
    execute replace(rating, subject_fields, subject_trip_scores);
  end if;

  if strpos(dossier, trip_score_fields) = 0 then
    if strpos(dossier, annual_months) = 0 or strpos(dossier, annual_history) = 0
      or strpos(dossier, rating_keys) = 0 or strpos(dossier, work_days) = 0 or strpos(dossier, trip_fields) = 0
      or dossier !~ eco_average_pattern then
      raise exception 'journey_dossier_trip_rating_fields_not_found';
    end if;

    dossier := replace(dossier, annual_months, all_months);
    dossier := replace(dossier, annual_history, filtered_annual_history);
    dossier := replace(dossier, rating_keys, rating_keys_with_trip_scores);
    dossier := replace(dossier, work_days, trip_ratings);
    dossier := replace(dossier, trip_fields, trip_score_fields);
    dossier := regexp_replace(dossier, eco_average_pattern, recent_averages);
    dossier := replace(dossier, $sql$|| r.rating$sql$, $sql$|| (r.rating - 'trip_scores')$sql$);
    dossier := replace(dossier, $sql$|| (r.rating - 'details')$sql$, $sql$|| (r.rating - 'details' - 'trip_scores')$sql$);
  end if;

  dossier := replace(dossier, $sql$from driver_trips j
    join rating_history r on r.month = date_trunc('month', j.last_trip_day::timestamp)::date
      and r.mode = public.journey_approval_mode(j)$sql$, $sql$from driver_trips j join public.journey_sheets sheet using (id)
    join rating_history r on r.month = date_trunc('month', j.last_trip_day::timestamp)::date
      and r.mode = public.journey_approval_mode(sheet)$sql$);
  if dossier <> original_dossier then
    execute dossier;
  end if;
end;
$$;

notify pgrst, 'reload schema';
commit;
