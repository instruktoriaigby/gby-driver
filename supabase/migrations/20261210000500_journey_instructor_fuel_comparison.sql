begin;

create or replace function public.journey_full_tank_comparison(p_id uuid)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('odometer', f.fuel_odometer, 'purchased', extra.liters,
    'calculated', case when j.end_odometer >= f.fuel_odometer and j.report_board_l100 > 0 then
      round(f.full_tank_capacity + extra.liters - (j.end_odometer - f.fuel_odometer) * j.report_board_l100 / 100, 3)
    end)
  from public.journey_sheets j
  cross join lateral (
    select e.* from public.journey_expenses e
    where e.journey_id = j.id and e.full_tank is true and e.recorded_at <= j.ended_at
    order by e.fuel_odometer desc, e.recorded_at desc, e.id desc limit 1
  ) f
  cross join lateral (
    select coalesce(sum(e.quantity_liters), 0) as liters from public.journey_expenses e
    where e.journey_id = j.id and e.expense_type = 'fuel'
      and (e.recorded_at, e.id) > (f.recorded_at, f.id) and e.recorded_at <= j.ended_at
  ) extra
  where j.id = p_id and exists (
    select from public.profiles p where p.id = auth.uid() and p.is_active is distinct from false
      and p.role::text = case public.journey_approval_mode(j)
        when 'car_transporter' then 'instructor' when 'truck' then 'truck_instructor' end
  )
$$;

commit;
