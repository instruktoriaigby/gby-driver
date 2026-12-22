begin;

do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_history_page(jsonb,jsonb,integer,timestamptz,uuid,uuid[],boolean)'::regprocedure
  );
  old_cursor constant text := '(p_before_at is null or (j.started_at, j.id) < (p_before_at, p_before_id))';
  old_order constant text := 'order by j.started_at desc, j.id desc';
begin
  if strpos(definition, old_cursor) = 0 or strpos(definition, old_order) = 0 then
    raise exception 'journey_history_end_order_source_not_found';
  end if;
  -- A null timestamp with a cursor ID continues through unfinished journeys.
  definition := replace(definition, old_cursor, $sql$(
    p_before_id is null
    or (j.ended_at, j.id) < (p_before_at, p_before_id)
    or (j.ended_at is null and (p_before_at is not null or j.id < p_before_id))
  )$sql$);
  execute replace(definition, old_order, 'order by j.ended_at desc nulls last, j.id desc');
end;
$$;

notify pgrst, 'reload schema';
commit;
