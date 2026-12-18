begin;

alter table public.journey_driver_misconduct
  add column updated_at timestamptz,
  add column updated_by uuid,
  add column removed_at timestamptz;
alter table public.journey_driver_conduct
  add column source_misconduct_id uuid references public.journey_driver_misconduct(id);

-- Recognize flags created by the original misconduct form without changing separate legacy flags.
update public.journey_driver_conduct f
set source_misconduct_id = (
  select e.id from public.journey_driver_misconduct e
  where e.driver_id = f.driver_id and e.fraud and e.comment = f.comment
    and e.recorded_by = f.changed_by
    and e.recorded_at between f.changed_at - interval '1 second' and f.changed_at
  order by e.recorded_at desc, e.id desc limit 1
)
where f.active;

do $$
declare
  definition text := pg_get_functiondef('public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure);
  account_flag constant text := $sql$'active', f.active, 'changed_at', f.changed_at, 'comment', case when f.active then f.comment end$sql$;
  historical_flag constant text := $sql$'active', true, 'changed_at', entry.recorded_at, 'comment', entry.comment$sql$;
  historical_filter constant text := 'entry.historical_driver_key = person.driver_key and entry.historical_fraud_active';
  history_fields constant text := $sql$jsonb_build_object('occurred_on', entry.occurred_on, 'comment', entry.comment, 'fraud', entry.fraud)$sql$;
  history_filter constant text := 'and entry.occurred_on between year_start and last_day';
begin
  if strpos(definition, account_flag) = 0 or strpos(definition, historical_flag) = 0
    or strpos(definition, historical_filter) = 0 or strpos(definition, history_fields) = 0
    or strpos(definition, history_filter) = 0 then
    raise exception 'journey_dossier_misconduct_edit_source_not_found';
  end if;
  definition := replace(definition, account_flag, account_flag || $sql$, 'entry_id', f.source_misconduct_id$sql$);
  definition := replace(definition, historical_flag, historical_flag || $sql$, 'entry_id', entry.id$sql$);
  definition := replace(definition, historical_filter,
    'entry.historical_driver_key = person.driver_key and entry.fraud and entry.removed_at is null');
  definition := replace(definition, history_fields, $sql$jsonb_build_object(
    'id', entry.id, 'version', coalesce(entry.updated_at, entry.recorded_at),
    'occurred_on', entry.occurred_on, 'comment', entry.comment, 'fraud', entry.fraud
  )$sql$);
  execute replace(definition, history_filter, history_filter || ' and entry.removed_at is null');
end;
$$;

create function public.journey_update_misconduct(
  p_driver_id uuid, p_historical_key text, p_journey_id uuid, p_driver_name text, p_secondary boolean,
  p_year integer, p_mode text, p_id uuid, p_expected timestamptz, p_occurred_on date,
  p_comment text, p_fraud boolean, p_remove boolean
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  dossier jsonb;
  saved public.journey_driver_misconduct;
  latest_fraud public.journey_driver_misconduct;
  actor uuid := auth.uid();
  changed_at timestamptz;
begin
  if actor is null or num_nonnulls(p_driver_id, p_historical_key) <> 1 then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if p_driver_id is not null then
    if not exists (
      select from public.journey_dossier_drivers() d where d.driver_id = p_driver_id
        and d.mode = any (public.journey_report_modes())
    ) then raise exception 'journey_forbidden' using errcode = '42501'; end if;
    perform pg_advisory_xact_lock(hashtextextended('journey-conduct:' || p_driver_id::text, 0));
  else
    dossier := public.journey_driver_dossier_report(p_journey_id, null, p_driver_name, p_secondary, p_year, p_mode);
    if dossier->>'misconduct_historical_key' is distinct from p_historical_key then
      raise exception 'journey_forbidden' using errcode = '42501';
    end if;
    perform pg_advisory_xact_lock(hashtextextended('journey-historical-misconduct:' || p_historical_key, 0));
  end if;
  if p_id is null or p_remove is null or p_occurred_on is null
    or p_occurred_on not between date '2000-01-01' and (now() at time zone 'Europe/Vilnius')::date
    or (not p_remove and (p_fraud is null or coalesce(char_length(btrim(p_comment)), 0) not between 1 and 1000)) then
    raise exception 'journey_invalid_edit';
  end if;

  select * into saved from public.journey_driver_misconduct e where e.id = p_id for update;
  if found then
    if (saved.driver_id, saved.historical_driver_key, saved.occurred_on)
      is distinct from (p_driver_id, p_historical_key, p_occurred_on) then
      raise exception 'journey_edit_conflict';
    end if;
    if p_expected is null and not p_remove and saved.removed_at is null and saved.updated_at is null
      and (saved.comment, saved.fraud, saved.recorded_by) is not distinct from (btrim(p_comment), p_fraud, actor) then
      return;
    end if;
    if saved.removed_at is not null or coalesce(saved.updated_at, saved.recorded_at) is distinct from p_expected then
      raise exception 'journey_edit_conflict';
    end if;
    changed_at := clock_timestamp();
    update public.journey_driver_misconduct set
      comment = case when p_remove then saved.comment else btrim(p_comment) end,
      fraud = case when p_remove then saved.fraud else p_fraud end,
      historical_fraud_active = false,
      updated_by = actor, updated_at = changed_at,
      removed_at = case when p_remove then changed_at end
    where id = p_id;
  else
    if p_expected is not null or p_remove or exists (
      select from public.journey_driver_misconduct e
      where (e.driver_id = p_driver_id or e.historical_driver_key = p_historical_key)
        and e.occurred_on = p_occurred_on and e.removed_at is null
    ) then raise exception 'journey_edit_conflict'; end if;
    insert into public.journey_driver_misconduct (id, driver_id, historical_driver_key, occurred_on, comment, fraud, recorded_by)
    values (p_id, p_driver_id, p_historical_key, p_occurred_on, btrim(p_comment), p_fraud, actor);
  end if;

  if p_driver_id is not null then
    select * into latest_fraud from public.journey_driver_misconduct e
    where e.driver_id = p_driver_id and e.fraud and e.removed_at is null
    order by e.occurred_on desc, e.recorded_at desc, e.id desc limit 1;
    if found then
      insert into public.journey_driver_conduct as flag (driver_id, active, comment, changed_by, changed_at, source_misconduct_id)
      values (p_driver_id, true, latest_fraud.comment, actor, clock_timestamp(), latest_fraud.id)
      on conflict (driver_id) do update set active = true, comment = excluded.comment,
        changed_by = excluded.changed_by, changed_at = excluded.changed_at, source_misconduct_id = excluded.source_misconduct_id
      where not flag.active or flag.source_misconduct_id is not null;
    else
      update public.journey_driver_conduct set active = false, changed_by = actor, changed_at = clock_timestamp(),
        source_misconduct_id = null
      where driver_id = p_driver_id and source_misconduct_id is not null;
    end if;
  end if;
end;
$$;

create function public.journey_driver_misconduct_warnings(p_years integer[])
returns table (year integer, driver_id uuid, historical_driver_key text, name_keys text[],
  misconduct_count bigint, misconduct_fraud_count bigint)
language sql stable security definer set search_path = ''
as $$
  with visible_accounts as (
    select d.driver_id, array_agg(distinct lower(regexp_replace(regexp_replace(btrim(d.driver_name), '_[0-9]{4}$', ''),
      '[[:space:]]+', ' ', 'g'))) as name_keys
    from public.journey_dossier_drivers() d
    where d.mode = any (public.journey_report_modes())
    group by d.driver_id
  )
  select extract(year from e.occurred_on)::integer, e.driver_id, e.historical_driver_key, coalesce(v.name_keys, '{}'::text[]),
    count(*), count(*) filter (where e.fraud)
  from public.journey_driver_misconduct e
  left join visible_accounts v using (driver_id)
  where e.removed_at is null and extract(year from e.occurred_on)::integer = any (p_years)
    and (v.driver_id is not null or split_part(e.historical_driver_key, ':', 1) = any (public.journey_report_modes()))
  group by 1, 2, 3, 4
$$;

revoke all on function public.journey_update_misconduct(uuid, text, uuid, text, boolean, integer, text,
    uuid, timestamptz, date, text, boolean, boolean), public.journey_driver_misconduct_warnings(integer[])
  from public, anon, authenticated;
grant execute on function public.journey_update_misconduct(uuid, text, uuid, text, boolean, integer, text,
    uuid, timestamptz, date, text, boolean, boolean), public.journey_driver_misconduct_warnings(integer[])
  to authenticated;

notify pgrst, 'reload schema';
commit;
