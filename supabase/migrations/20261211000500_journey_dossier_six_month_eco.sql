begin;

do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure
  );
  previous_range constant text := 'where ended_at is not null and last_trip_day between recent_start and last_day)';
  eco_range constant text := $body$where ended_at is not null and last_trip_day between
        (last_day + 1 - interval '6 months')::date and last_day)$body$;
begin
  if strpos(definition, previous_range) > 0 then
    execute replace(definition, previous_range, eco_range);
  elsif strpos(definition, '(last_day + 1 - interval ''6 months'')::date and last_day)') = 0 then
    raise exception 'journey_dossier_eco_range_not_found';
  end if;
end;
$$;

notify pgrst, 'reload schema';
commit;
