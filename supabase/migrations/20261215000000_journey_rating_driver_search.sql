begin;

do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_driver_rating_data(date,text,integer,text[])'::regprocedure
  );
  search_declaration constant text := $sql$result jsonb;
  search_terms text[] := case when p_subject_keys[1] = ':driver-search' then
    regexp_split_to_array(
      lower(regexp_replace(normalize(p_subject_keys[2], NFD), U&'[\0300-\036f]', '', 'g')),
      '[[:space:]]+'
    )
  end;$sql$;
  page_source constant text := $sql$), page as (
    select * from ranked order by place nulls last, driver_name, driver_key$sql$;
  filtered_page_source constant text := $sql$), filtered as materialized (
    select r.* from ranked r
    where not exists (
      select from unnest(search_terms) term(word)
      where term.word <> '' and position(term.word in
        lower(regexp_replace(normalize(coalesce(r.driver_name, ''), NFD), U&'[\0300-\036f]', '', 'g'))
      ) = 0
    )
  ), page as (
    select * from filtered order by place nulls last, driver_name, driver_key$sql$;
  subject_branch constant text := 'select case when p_subject_keys is not null then coalesce((';
  search_branch constant text := $sql$select case when p_subject_keys is not null and p_subject_keys[1] is distinct from ':driver-search' then coalesce(($sql$;
  total_field constant text := $sql$'total', (select count(*) from ranked),$sql$;
  filtered_total constant text := $sql$'total', (select count(*) from filtered),$sql$;
begin
  if strpos(definition, filtered_page_source) > 0 then
    return;
  end if;
  if strpos(definition, 'result jsonb;') = 0 or strpos(definition, page_source) = 0
    or strpos(definition, subject_branch) = 0 or strpos(definition, total_field) = 0 then
    raise exception 'journey_rating_search_fields_not_found';
  end if;
  definition := replace(definition, 'result jsonb;', search_declaration);
  definition := replace(definition, page_source, filtered_page_source);
  definition := replace(definition, subject_branch, search_branch);
  execute replace(definition, total_field, filtered_total);
end;
$$;

create or replace function public.journey_driver_rating_search(
  p_month date, p_mode text, p_page integer, p_search text
)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
begin
  if not coalesce(p_mode = any (public.journey_report_modes()), false) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if char_length(p_search) > 150 then
    raise exception 'journey_rating_invalid_search';
  end if;
  return public.journey_driver_rating_data(p_month, p_mode, p_page, array[':driver-search', p_search]);
end;
$$;

revoke all on function public.journey_driver_rating_search(date,text,integer,text) from public, anon, authenticated;
grant execute on function public.journey_driver_rating_search(date,text,integer,text) to authenticated;

notify pgrst, 'reload schema';
commit;
