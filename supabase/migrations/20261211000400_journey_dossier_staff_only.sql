begin;

do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure
  );
  self_access_start integer := strpos(definition, '  if own_report then');
  staff_guard_start integer := strpos(definition,
    '  if cardinality(modes) = 0 or (p_mode is not null and not (p_mode = any (modes))) then');
begin
  if staff_guard_start = 0 or self_access_start >= staff_guard_start then
    raise exception 'journey_dossier_staff_guard_not_found';
  end if;
  if self_access_start > 0 then
    execute overlay(definition placing '' from self_access_start for staff_guard_start - self_access_start);
  end if;
end;
$$;

notify pgrst, 'reload schema';
commit;
