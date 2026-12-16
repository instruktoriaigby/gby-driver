begin;

do $$
declare
  rating_definition text := pg_get_functiondef(
    'public.journey_driver_rating_data(date,text,integer,text[])'::regprocedure
  );
  dossier_definition text := pg_get_functiondef(
    'public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure
  );
  rating_fields constant text := $fields$'partial', r.orders_partial, 'month_closed', month_closed)$fields$;
  detail_fields constant text := $fields$'partial', r.orders_partial, 'month_closed', month_closed,
      'details', jsonb_build_object(
        'ranked_count', (select count(*) from ranked where score is not null),
        'trip_count', r.trip_count, 'distance', r.distance, 'distance_per_day', r.distance_per_day,
        'distance_score', r.distance_score, 'eco', r.eco, 'order_score', r.order_score,
        'orders', r.orders, 'orders_per_day', r.orders_per_day,
        'covered_days', r.covered_days, 'calendar_days', r.calendar_days, 'incidents', r.incidents,
        'has_identity', r.has_identity, 'valid_trips', r.valid_trips,
        'has_eco', r.has_eco, 'has_orders', r.has_orders
      ))$fields$;
  dossier_fields constant text := $fields$|| r.rating$fields$;
  dossier_summary constant text := $fields$|| (r.rating - 'details')$fields$;
begin
  if strpos(rating_definition, detail_fields) = 0 then
    if strpos(rating_definition, rating_fields) = 0 then
      raise exception 'journey_rating_summary_fields_not_found';
    end if;
    execute replace(rating_definition, rating_fields, detail_fields);
  end if;
  if strpos(dossier_definition, dossier_summary) = 0 then
    if strpos(dossier_definition, dossier_fields) = 0 then
      raise exception 'journey_dossier_rating_fields_not_found';
    end if;
    execute replace(dossier_definition, dossier_fields, dossier_summary);
  end if;
end;
$$;

create or replace function public.journey_driver_rating(p_month date, p_mode text, p_page integer)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  report_modes text[] := public.journey_report_modes();
  personal boolean := cardinality(report_modes) = 0 and public.journey_driver_name() is not null;
begin
  if p_mode is null or p_mode not in ('car_transporter', 'truck')
    or (not personal and not (p_mode = any (report_modes))) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if personal then
    if p_month < date '2026-10-01' then
      return jsonb_build_object('score', null);
    end if;
    return jsonb_build_object('score', null)
      || public.journey_driver_rating_data(p_month, p_mode, p_page, array[auth.uid()::text]);
  end if;
  return public.journey_driver_rating_data(p_month, p_mode, p_page, null);
end;
$$;

notify pgrst, 'reload schema';
commit;
