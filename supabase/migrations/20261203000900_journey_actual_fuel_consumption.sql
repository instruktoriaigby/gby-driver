begin;

create function public.journey_fuel_purchased(public.journey_sheets)
returns numeric language sql stable security definer set search_path = ''
as $$
  select case when public.journey_assigned_to_me(($1).id) or public.journey_can_review_trip(($1).id) then
    (select coalesce(sum(e.quantity_liters), 0)
     from public.journey_sheets j join public.journey_expenses e on e.journey_id = j.id
     where j.id = ($1).id and e.expense_type = 'fuel'
       and e.recorded_at <= coalesce(j.ended_at,
         (j.report_progress->>'measured_at')::timestamptz, statement_timestamp()))
  end
$$;

revoke all on function public.journey_fuel_purchased(public.journey_sheets) from public, anon, authenticated;
grant execute on function public.journey_fuel_purchased(public.journey_sheets) to authenticated;

notify pgrst, 'reload schema';
commit;
