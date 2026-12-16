begin;

create table if not exists public.journey_imported_incidents (
  source text not null,
  source_id text not null,
  source_row integer not null check (source_row > 0),
  incident_type text not null check (incident_type in ('fuel_theft', 'cargo_theft', 'cargo_damage')),
  occurred_on date not null,
  truck_number text check (truck_number ~ '^[A-Z0-9]{2,20}$'),
  fuel_liters numeric(10,3),
  match_basis text not null check (
    match_basis in ('plate_date_driver', 'plate_date', 'multiple_trips', 'driver_mismatch', 'no_trip', 'no_plate')
  ),
  candidate_journey_id uuid,
  journey_id uuid references public.journey_sheets(id) on delete set null,
  primary key (source, source_id),
  check (
    (incident_type = 'fuel_theft' and fuel_liters is not null and fuel_liters > 0)
    or (incident_type <> 'fuel_theft' and fuel_liters is null)
  ),
  check (
    (match_basis in ('plate_date_driver', 'plate_date') and candidate_journey_id is not null)
    or (match_basis not in ('plate_date_driver', 'plate_date') and candidate_journey_id is null)
  ),
  check (journey_id is null or (candidate_journey_id is not null and journey_id = candidate_journey_id))
);

create index if not exists journey_imported_incidents_journey
  on public.journey_imported_incidents (journey_id) where journey_id is not null;

alter table public.journey_imported_incidents enable row level security;
revoke all on public.journey_imported_incidents from public, anon, authenticated;

commit;
