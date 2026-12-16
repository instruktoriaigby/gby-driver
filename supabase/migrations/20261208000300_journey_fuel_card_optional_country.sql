begin;

alter table public.journey_expenses
  alter column country drop not null,
  add constraint journey_expenses_country_required_check
    check (country is not null or payment_method = 'fuel_card');

notify pgrst, 'reload schema';
commit;
