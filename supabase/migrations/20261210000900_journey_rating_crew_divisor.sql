begin;

do $$
declare
  definition text := pg_get_functiondef('public.journey_driver_rating_data(date,text,integer,text[])'::regprocedure);
  previous_divisor constant text := 'when c.crew_size > 1 then 1.5 else 1 end as distance';
  new_divisor constant text := 'when c.crew_size > 1 then 1.7 else 1 end as distance';
begin
  if strpos(definition, previous_divisor) > 0 then
    execute replace(definition, previous_divisor, new_divisor);
  elsif strpos(definition, new_divisor) = 0 then
    raise exception 'journey_rating_crew_divisor_not_found';
  end if;
end;
$$;

commit;
