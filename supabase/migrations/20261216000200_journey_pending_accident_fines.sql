begin;

create or replace function public.journey_pending_review_counts()
returns jsonb language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'expenses', (select count(*) from public.journey_pending_expenses()),
    'startDates', (select count(*) from public.journey_pending_start_dates()),
    'accidentFines', (select count(*)
      from public.journey_traffic_accident_events e
      join public.journey_sheets j on j.id = e.journey_id
      where public.journey_report_editable(j) and not exists (
        select from public.journey_accident_fine_reviews r
        where r.journey_id = e.journey_id and r.event_key = e.event_key
      ))
  )
$$;

notify pgrst, 'reload schema';
commit;
