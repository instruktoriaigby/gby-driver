begin;

do $$
declare
  rating text := pg_get_functiondef('public.journey_driver_rating_data(date,text,integer,text[])'::regprocedure);
  incident_total constant text := 't.accidents + t.defects + t.fuel_thefts + t.cargo_thefts + t.blocks';
  with_warnings constant text := incident_total || ' + t.audit_warnings';
begin
  if strpos(rating, with_warnings) > 0 then return; end if;
  if strpos(rating, 'as audit_warnings') = 0
    or (length(rating) - length(replace(rating, incident_total, ''))) / length(incident_total) <> 3 then
    raise exception 'journey_toyota_warning_score_source_not_found';
  end if;
  execute replace(rating, incident_total, with_warnings);
end;
$$;

notify pgrst, 'reload schema';
commit;
