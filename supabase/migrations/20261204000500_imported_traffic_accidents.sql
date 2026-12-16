begin;

alter table public.journey_imported_incidents
  drop constraint journey_imported_incidents_incident_type_check,
  add constraint journey_imported_incidents_incident_type_check
    check (incident_type in ('fuel_theft', 'cargo_theft', 'cargo_damage', 'traffic_accident'));

commit;
