begin;

alter table public.journey_expenses
  alter column amount drop not null,
  alter column currency drop not null,
  add constraint journey_expense_amount_currency_check check (
    (amount is not null and currency is not null)
    or (payment_method = 'fuel_card' and expense_type in ('fuel', 'adblue')
      and amount is null and currency is null)
  );

notify pgrst, 'reload schema';
commit;
