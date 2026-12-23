begin;

-- Only strip a final numeric tag for account lookup. Keep the original file
-- value for the register, review decisions and exact trip crew comparison.
create or replace function public.journey_defect_account_key(p_name text)
returns text language sql immutable strict set search_path = ''
as $$
  select public.journey_incident_driver_key(
    regexp_replace(btrim(p_name), '_[0-9]+[[:space:]]*$', '')
  )
$$;
revoke all on function public.journey_defect_account_key(text) from public, anon, authenticated;

do $$
declare
  definition text := pg_get_functiondef(
    'public.journey_sync_defects(jsonb,boolean,date,date,boolean)'::regprocedure
  );
  account_key constant text := 'public.journey_incident_driver_key(d.driver_name) as name_key';
  account_join constant text := 'left join unique_accounts u on u.name_key = i.name_key';
begin
  if strpos(definition, 'public.journey_defect_account_key(i.driver)') > 0 then return; end if;
  if strpos(definition, account_key) = 0 or strpos(definition, account_join) = 0 then
    raise exception 'journey_defect_account_lookup_not_found';
  end if;
  definition := replace(definition, account_key, 'public.journey_defect_account_key(d.driver_name) as name_key');
  execute replace(definition, account_join,
    'left join unique_accounts u on u.name_key = public.journey_defect_account_key(i.driver)');
end;
$$;

notify pgrst, 'reload schema';
commit;
