begin;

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
    return jsonb_build_object('score',
      public.journey_driver_rating_data(p_month, p_mode, p_page, array[auth.uid()::text])->'score');
  end if;
  return public.journey_driver_rating_data(p_month, p_mode, p_page, null);
end;
$$;

do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure
  );
  rating_source constant text := 'from rating_months m';
  visible_rating_source constant text := rating_source
    || ' where not own_report or m.month >= date ''2026-10-01''';
begin
  if strpos(definition, visible_rating_source) = 0 then
    if strpos(definition, rating_source) = 0 then
      raise exception 'journey_dossier_rating_source_not_found';
    end if;
    execute replace(definition, rating_source, visible_rating_source);
  end if;
end;
$$;

notify pgrst, 'reload schema';
commit;
