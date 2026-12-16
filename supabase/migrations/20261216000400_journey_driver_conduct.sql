begin;

create table public.journey_driver_conduct (
  driver_id uuid primary key references public.profiles(id),
  active boolean not null,
  comment text not null check (char_length(btrim(comment)) between 1 and 1000),
  changed_by uuid not null,
  changed_at timestamptz not null default now()
);
alter table public.journey_driver_conduct enable row level security;
revoke all on public.journey_driver_conduct from public, anon, authenticated;

create function public.journey_driver_conduct_flags()
returns table (driver_id uuid, name_keys text[], conduct_comment text)
language sql stable security definer set search_path = ''
as $$
  select f.driver_id, array[lower(regexp_replace(regexp_replace(btrim(d.driver_name), '_[0-9]{4}$', ''),
    '[[:space:]]+', ' ', 'g'))], f.comment
  from public.journey_driver_conduct f join public.journey_dossier_drivers() d using (driver_id)
  where f.active and d.mode = any (public.journey_report_modes())
$$;

create function public.journey_set_driver_conduct(p_driver_id uuid, p_active boolean, p_comment text, p_expected timestamptz)
returns void language plpgsql security definer set search_path = ''
as $$
declare saved public.journey_driver_conduct;
begin
  if not exists (select from public.journey_dossier_drivers() d where d.driver_id = p_driver_id
    and d.mode = any (public.journey_report_modes())) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('journey-conduct:' || p_driver_id::text, 0));
  select * into saved from public.journey_driver_conduct f where f.driver_id = p_driver_id;
  if saved.changed_at is distinct from p_expected then raise exception 'journey_edit_conflict'; end if;
  if p_active is null or (p_active and coalesce(char_length(btrim(p_comment)), 0) not between 1 and 1000)
    or (not p_active and saved.driver_id is null) then raise exception 'journey_invalid_edit'; end if;
  insert into public.journey_driver_conduct as f (driver_id, active, comment, changed_by, changed_at)
  values (p_driver_id, p_active, case when p_active then btrim(p_comment) else saved.comment end, auth.uid(), clock_timestamp())
  on conflict (driver_id) do update set active = excluded.active, comment = excluded.comment,
    changed_by = excluded.changed_by, changed_at = excluded.changed_at;
end;
$$;

do $$
declare
  definition text := pg_get_functiondef('public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure);
  anchor constant text := '''staff_view'', not own_report';
  accounting text := pg_get_functiondef('public.journey_accounting_rows(uuid[])'::regprocedure);
begin
  if strpos(definition, anchor) = 0 then raise exception 'journey_dossier_conduct_source_not_found'; end if;
  execute replace(definition, anchor, $sql$'conduct_driver_id', case when not own_report and
      person.driver_key ~* '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$' then person.driver_key end,
    'conduct', (select jsonb_build_object('active', f.active, 'changed_at', f.changed_at,
      'comment', case when f.active then f.comment end)
      from public.journey_driver_conduct f where not own_report and f.driver_id::text = person.driver_key),
    'staff_view', not own_report$sql$);
  execute replace(accounting, $sql$'transport_mode', public.journey_approval_mode(j))$sql$,
    $sql$'transport_mode', public.journey_approval_mode(j),
      'conduct_comment', (select f.comment from public.journey_driver_conduct f where f.driver_id = j.driver_id and f.active))$sql$);
end;
$$;

revoke all on function public.journey_driver_conduct_flags(),
  public.journey_set_driver_conduct(uuid,boolean,text,timestamptz) from public, anon, authenticated;
grant execute on function public.journey_driver_conduct_flags(),
  public.journey_set_driver_conduct(uuid,boolean,text,timestamptz) to authenticated;

notify pgrst, 'reload schema';
commit;
