begin;

do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_driver_rating_data(date,text,integer,text[])'::regprocedure
  );
  count_fields constant text := 'sum(incidents) as incidents,';
  block_count_fields constant text := 'sum(blocks) as block_count, ' || count_fields;
  personal_fields constant text := $fields$'incidents', r.incidents,$fields$;
  personal_block_fields constant text := personal_fields || $fields$ 'block_count', r.block_count,$fields$;
begin
  if strpos(definition, block_count_fields) = 0 or strpos(definition, personal_block_fields) = 0 then
    if strpos(definition, count_fields) = 0 or strpos(definition, personal_fields) = 0 then
      raise exception 'journey_rating_block_count_fields_not_found';
    end if;
    if strpos(definition, block_count_fields) = 0 then
      definition := replace(definition, count_fields, block_count_fields);
    end if;
    if strpos(definition, personal_block_fields) = 0 then
      definition := replace(definition, personal_fields, personal_block_fields);
    end if;
    execute definition;
  end if;
end;
$$;

notify pgrst, 'reload schema';
commit;
