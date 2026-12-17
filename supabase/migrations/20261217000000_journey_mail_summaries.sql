begin;

-- Use the single internal recipient already marked to receive copies.
-- With no unique configured address, leave automatic notices queued.
create function public.journey_automatic_notice_addresses()
returns text[] language sql stable set search_path = ''
as $$
  select case when count(*) = 1 then array[min(lower(btrim(email)))] else array[]::text[] end
  from public.journey_approval_notification_recipients
  where receives_copy and btrim(email) ~ '^[^[:space:]@,;<>]+@[^[:space:]@,;<>]+$'
$$;
revoke all on function public.journey_automatic_notice_addresses() from public, anon, authenticated;

do $$
declare
  definition text := pg_get_functiondef('public.journey_claim_approval_mail()'::regprocedure);
  routing constant text := 'when q.kind in (''fine'', ''start_date'', ''start_fuel'', ''report_review'', ''expense_review'')';
  exclude_driver constant text := 'and lower(target.addresses[1]) is distinct from lower(driver.email)';
begin
  if strpos(definition, routing) = 0 or strpos(definition, exclude_driver) = 0 then
    raise exception 'journey_approval_mail_source_changed';
  end if;
  execute replace(replace(definition, routing, $routing$
        when q.manager_id is null and q.kind = 'personal_expense' and exists (
          select from public.journey_approval_mail review
          where review.source_id = q.source_id and review.kind = 'expense_review' and review.cancelled_at is null
        ) then array[]::text[]
        when q.manager_id is null then public.journey_automatic_notice_addresses()
        $routing$ || routing), exclude_driver,
    'and (q.manager_id is null or lower(target.addresses[1]) is distinct from lower(driver.email))');
end;
$$;

create function public.journey_report_review_mail_details(p_id uuid, p_lease uuid)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'journey', jsonb_build_object('driver_name', j.driver_name, 'truck_number', j.truck_number,
      'transport_mode', public.journey_approval_mode(j),
      'started_at', j.started_at, 'ended_at', j.ended_at, 'start_fuel', j.start_fuel, 'end_fuel', j.end_fuel,
      'start_odometer', j.start_odometer, 'end_odometer', j.end_odometer,
      'report_eco_score', j.report_eco_score, 'report_board_l100', j.report_board_l100,
      'fuel_purchased_override', j.fuel_purchased_override, 'fuel_theft_count', j.fuel_theft_count,
      'fuel_stolen_liters', j.fuel_stolen_liters),
    'fuel_purchased', (select coalesce(sum(e.quantity_liters), 0) from public.journey_expenses e
      where e.journey_id = j.id and e.expense_type = 'fuel' and e.recorded_at <= j.ended_at))
  from public.journey_approval_mail q join public.journey_sheets j on j.id = q.journey_id
  where q.id = p_id and q.lease = p_lease and q.kind = 'report_review'
    and q.sent_at is null and q.cancelled_at is null and q.failed_at is null
    and j.ended_at is not null and j.report_approved_at is null
$$;
revoke all on function public.journey_report_review_mail_details(uuid,uuid) from public, anon, authenticated;
grant execute on function public.journey_report_review_mail_details(uuid,uuid) to service_role;

notify pgrst, 'reload schema';
commit;
