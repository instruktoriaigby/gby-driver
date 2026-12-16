begin;

alter table public.truck_acceptance_reviews
  add column fleet_kind text
    check (fleet_kind in ('expedition', 'own_fleet'));

notify pgrst, 'reload schema';
commit;
