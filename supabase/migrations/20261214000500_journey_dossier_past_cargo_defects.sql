begin;

do $$
declare
  dossier text := pg_get_functiondef(
    'public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure
  );
  incident_window constant text := $sql$where h.occurred_on between year_start and last_day
      and (h.driver_name_key$sql$;
  expanded_window constant text := $sql$where (h.occurred_on between year_start and last_day
      or (h.kind = 'cargo_damage' and h.occurred_on < year_start))
      and (h.driver_name_key$sql$;
  annual_source constant text := $sql$from incident_entries h
  ), driving as ($sql$;
  annual_only_source constant text := $sql$from incident_entries h
    where h.occurred_on >= year_start
  ), driving as ($sql$;
  annual_events constant text := $sql$from incident_entries h where h.kind in ('traffic_accident', 'cargo_damage')), '[]'::jsonb),$sql$;
  split_events constant text := $sql$from incident_entries h where h.kind in ('traffic_accident', 'cargo_damage')
        and h.occurred_on >= year_start), '[]'::jsonb),
    'past_cargo_defect_entries', coalesce((select jsonb_agg(to_jsonb(h) order by h.occurred_on desc, h.source_id, h.indicator, h.comment)
      from incident_entries h where h.kind = 'cargo_damage' and h.occurred_on < year_start), '[]'::jsonb),$sql$;
begin
  if strpos(dossier, split_events) > 0 then
    return;
  end if;
  if strpos(dossier, incident_window) = 0 or strpos(dossier, annual_source) = 0 or strpos(dossier, annual_events) = 0 then
    raise exception 'journey_dossier_cargo_defect_history_fields_not_found';
  end if;
  dossier := replace(dossier, incident_window, expanded_window);
  dossier := replace(dossier, annual_source, annual_only_source);
  execute replace(dossier, annual_events, split_events);
end;
$$;

notify pgrst, 'reload schema';
commit;
