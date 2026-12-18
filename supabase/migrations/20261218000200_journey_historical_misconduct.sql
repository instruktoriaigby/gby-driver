begin;

alter table public.journey_driver_misconduct
  alter column driver_id drop not null,
  add column historical_driver_key text,
  add column historical_fraud_active boolean not null default false,
  add constraint journey_misconduct_driver_identity check (
    num_nonnulls(driver_id, historical_driver_key) = 1
    and (not historical_fraud_active or (fraud and historical_driver_key is not null))
  );
create index journey_misconduct_historical_driver_date
  on public.journey_driver_misconduct (historical_driver_key, occurred_on desc, recorded_at desc)
  where historical_driver_key is not null;

do $$
declare
  definition text := pg_get_functiondef('public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure);
  conduct_lookup constant text := $sql$'conduct', (select jsonb_build_object('active', f.active, 'changed_at', f.changed_at,
      'comment', case when f.active then f.comment end)
      from public.journey_driver_conduct f where not own_report and f.driver_id::text = person.driver_key),$sql$;
  misconduct_scope constant text := $sql$then person.driver_key::uuid end
      and entry.occurred_on between year_start and last_day$sql$;
  misconduct_account constant text := 'where entry.driver_id = case';
begin
  if strpos(definition, conduct_lookup) = 0 or strpos(definition, misconduct_scope) = 0
    or strpos(definition, misconduct_account) = 0 then
    raise exception 'journey_dossier_historical_misconduct_source_not_found';
  end if;
  definition := replace(definition, conduct_lookup, $sql$'conduct', case when not own_report then coalesce(
    (select jsonb_build_object('active', f.active, 'changed_at', f.changed_at, 'comment', case when f.active then f.comment end)
      from public.journey_driver_conduct f where f.driver_id::text = person.driver_key),
    (select jsonb_build_object('active', true, 'changed_at', entry.recorded_at, 'comment', entry.comment)
      from public.journey_driver_misconduct entry
      where entry.historical_driver_key = person.driver_key and entry.historical_fraud_active
      order by entry.recorded_at desc, entry.id desc limit 1)
  ) end,
    'misconduct_historical_key', case when not own_report
      and split_part(person.driver_key, ':', 1) = any (modes) then person.driver_key end,$sql$);
  definition := replace(definition, misconduct_account, 'where (entry.driver_id = case');
  execute replace(definition, misconduct_scope, $sql$then person.driver_key::uuid end
      or entry.historical_driver_key = person.driver_key)
      and entry.occurred_on between year_start and last_day$sql$);
end;
$$;

create function public.journey_save_historical_misconduct(
  p_key text, p_journey_id uuid, p_driver_name text, p_secondary boolean, p_year integer, p_mode text,
  p_id uuid, p_occurred_on date, p_comment text, p_fraud boolean, p_expected timestamptz
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  dossier jsonb;
  saved public.journey_driver_misconduct;
  active_since timestamptz;
begin
  if auth.uid() is null or p_key is null
    or not coalesce(split_part(p_key, ':', 1) = any (public.journey_report_modes()), false) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  dossier := public.journey_driver_dossier_report(p_journey_id, null, p_driver_name, p_secondary, p_year, p_mode);
  if dossier->>'misconduct_historical_key' is distinct from p_key then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('journey-historical-misconduct:' || p_key, 0));
  if p_id is not null then
    if p_fraud is null or p_occurred_on is null
      or p_occurred_on not between date '2000-01-01' and (now() at time zone 'Europe/Vilnius')::date
      or coalesce(char_length(btrim(p_comment)), 0) not between 1 and 1000 then
      raise exception 'journey_invalid_edit';
    end if;
    select * into saved from public.journey_driver_misconduct where id = p_id;
    if found then
      if (saved.historical_driver_key, saved.occurred_on, saved.comment, saved.fraud, saved.recorded_by)
        is distinct from (p_key, p_occurred_on, btrim(p_comment), p_fraud, auth.uid()) then
        raise exception 'journey_edit_conflict';
      end if;
      return;
    end if;
  end if;

  if p_id is null or p_fraud then
    select max(entry.recorded_at) into active_since from public.journey_driver_misconduct entry
    where entry.historical_driver_key = p_key and entry.historical_fraud_active;
    if active_since is distinct from p_expected then raise exception 'journey_edit_conflict'; end if;
    update public.journey_driver_misconduct set historical_fraud_active = false
    where historical_driver_key = p_key and historical_fraud_active;
  end if;

  if p_id is not null then
    insert into public.journey_driver_misconduct
      (id, historical_driver_key, occurred_on, comment, fraud, recorded_by, historical_fraud_active)
    values (p_id, p_key, p_occurred_on, btrim(p_comment), p_fraud, auth.uid(), p_fraud);
  end if;
end;
$$;

revoke all on function public.journey_save_historical_misconduct(text, uuid, text, boolean, integer, text,
  uuid, date, text, boolean, timestamptz) from public, anon, authenticated;
grant execute on function public.journey_save_historical_misconduct(text, uuid, text, boolean, integer, text,
  uuid, date, text, boolean, timestamptz) to authenticated;

notify pgrst, 'reload schema';
commit;
