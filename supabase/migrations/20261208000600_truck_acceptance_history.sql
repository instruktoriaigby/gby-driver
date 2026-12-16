begin;

create function public.truck_acceptance_quality(p_report jsonb)
returns jsonb language sql immutable set search_path = ''
as $$
  with criteria as (
    select item.key, item.value, item.ordinality,
      translate(lower(btrim(item.value)), 'ąčęėįšųūž', 'aceeisuuz') as rating
    from (values
      ('platform_condition', p_report->>'platform_condition', 1),
      ('platform_order', p_report->>'platform_order', 2),
      ('safety_fences_condition', p_report->>'safety_fences_condition', 3),
      ('semi_trailer_condition', p_report->>'semi_trailer_condition', 4),
      ('straps_condition', p_report->>'straps_condition', 5),
      ('work_inventory_condition', p_report->>'work_inventory_condition', 6),
      ('fastening_condition', p_report->>'fastening_condition', 7),
      ('exterior_cleanliness', coalesce(nullif(p_report->>'truck_exterior_cleanliness', ''), p_report->>'exterior_cleanliness'), 8),
      ('windshield_condition', p_report->>'windshield_condition', 9),
      ('lights_condition', p_report->>'lights_condition', 10)
    ) item(key, value, ordinality)
    where item.value is not null and btrim(item.value) not in ('', '-', '—')
  ), graded as (
    select *, case
      when rating in ('blokas', 'block', 'su pazeidimais', 'damaged', 'neveikia', 'not_working') then 0
      when rating in ('ispejimas', 'warning', 'minimalus pazeidimai', 'minor', 'pazeisti', 'damaged_lights') then 1
      when rating in ('gerai', 'good') then 2
      when rating in ('puikiai', 'excellent', 'be pazeidimu', 'ok', 'veikia', 'working') then 3
    end as points
    from criteria
  )
  select jsonb_build_object(
    'points', sum(points), 'maximum', count(points) * 3,
    'severity', case
      when bool_or(rating in ('blokas', 'block')) then 'block'
      when bool_or(rating in ('ispejimas', 'warning')) then 'warning'
    end,
    'criteria', coalesce(jsonb_agg(jsonb_build_object(
      'key', key, 'value', value, 'rating', rating, 'points', points) order by ordinality), '[]'::jsonb)
  )
  from graded
$$;

create function public.truck_acceptance_history(p_mode text, p_search text, p_page integer default 0)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  query_text text := lower(regexp_replace(btrim(coalesce(p_search, '')), '[[:space:]]+', ' ', 'g'));
  plate_query text;
  response jsonb;
begin
  if p_mode is null or p_mode not in ('truck', 'car_transporter') or not exists (
    select from public.profiles p where p.id = auth.uid() and p.is_active is distinct from false
      and (p.role::text = 'admin'
        or (p_mode = 'car_transporter' and p.role::text in ('instructor', 'master_driver'))
        or (p_mode = 'truck' and p.role::text in ('truck_instructor', 'truck_master_driver')))
  ) then raise exception 'truck_acceptance_history_forbidden' using errcode = '42501'; end if;
  if char_length(query_text) not between 2 and 120 or p_page is null or p_page not between 0 and 100000 then
    raise exception 'truck_acceptance_history_invalid_search';
  end if;
  plate_query := regexp_replace(query_text, '[[:space:]-]+', '', 'g');
  query_text := translate(query_text, 'ąčęėįšųūž', 'aceeisuuz');

  with matched as materialized (
    select r.id, r.report_date, r.truck_number, r.driver_name,
      public.truck_acceptance_quality(to_jsonb(r)) as quality
    from public.truck_acceptance_reports r
    where coalesce(r.transport_mode::text, 'car_transporter') = p_mode
      and ((char_length(plate_query) >= 2 and
        strpos(regexp_replace(lower(r.truck_number), '[[:space:]-]+', '', 'g'), plate_query) > 0)
        or strpos(translate(lower(regexp_replace(btrim(r.driver_name), '[[:space:]]+', ' ', 'g')),
          'ąčęėįšųūž', 'aceeisuuz'), query_text) > 0)
  ), current_page as (
    select * from matched order by report_date desc nulls last, id desc
    limit 25 offset (p_page * 25)
  )
  select jsonb_build_object(
    'total', (select count(*) from matched),
    'flagged', (select count(*) from matched where quality->>'severity' is not null),
    'reports', coalesce((select jsonb_agg(to_jsonb(r) order by r.report_date desc nulls last, r.id desc)
      from current_page r), '[]'::jsonb)
  ) into response;
  return response;
end;
$$;

revoke all on function public.truck_acceptance_quality(jsonb),
  public.truck_acceptance_history(text, text, integer) from public, anon, authenticated;
grant execute on function public.truck_acceptance_history(text, text, integer) to authenticated;

notify pgrst, 'reload schema';
commit;
