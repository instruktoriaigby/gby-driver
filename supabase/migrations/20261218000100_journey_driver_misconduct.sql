begin;

create table public.journey_driver_misconduct (
  id uuid primary key,
  driver_id uuid not null references public.profiles(id),
  occurred_on date not null,
  comment text not null check (char_length(btrim(comment)) between 1 and 1000),
  fraud boolean not null,
  recorded_by uuid not null,
  recorded_at timestamptz not null default clock_timestamp()
);
create index journey_driver_misconduct_driver_date
  on public.journey_driver_misconduct (driver_id, occurred_on desc, recorded_at desc);
alter table public.journey_driver_misconduct enable row level security;
revoke all on public.journey_driver_misconduct from public, anon, authenticated;

create function public.journey_add_driver_misconduct(
  p_id uuid, p_driver_id uuid, p_occurred_on date, p_comment text, p_fraud boolean, p_expected timestamptz
)
returns void language plpgsql security definer set search_path = ''
as $$
declare saved public.journey_driver_misconduct;
begin
  if auth.uid() is null or not exists (
    select from public.journey_dossier_drivers() d where d.driver_id = p_driver_id
      and d.mode = any (public.journey_report_modes())
  ) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if p_id is null or p_fraud is null or p_occurred_on is null
    or p_occurred_on not between date '2000-01-01' and (now() at time zone 'Europe/Vilnius')::date
    or coalesce(char_length(btrim(p_comment)), 0) not between 1 and 1000 then
    raise exception 'journey_invalid_edit';
  end if;

  insert into public.journey_driver_misconduct (id, driver_id, occurred_on, comment, fraud, recorded_by)
  values (p_id, p_driver_id, p_occurred_on, btrim(p_comment), p_fraud, auth.uid())
  on conflict (id) do nothing;
  if not found then
    select * into saved from public.journey_driver_misconduct where id = p_id;
    if (saved.driver_id, saved.occurred_on, saved.comment, saved.fraud, saved.recorded_by)
      is distinct from (p_driver_id, p_occurred_on, btrim(p_comment), p_fraud, auth.uid()) then
      raise exception 'journey_edit_conflict';
    end if;
    return;
  end if;

  if p_fraud then
    perform public.journey_set_driver_conduct(p_driver_id, true, p_comment, p_expected);
  end if;
end;
$$;
revoke all on function public.journey_add_driver_misconduct(uuid, uuid, date, text, boolean, timestamptz)
  from public, anon, authenticated;
grant execute on function public.journey_add_driver_misconduct(uuid, uuid, date, text, boolean, timestamptz)
  to authenticated;

do $$
declare
  definition text := pg_get_functiondef('public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure);
  anchor constant text := '''staff_view'', not own_report';
begin
  if strpos(definition, anchor) = 0 then raise exception 'journey_dossier_conduct_source_not_found'; end if;
  execute replace(definition, anchor, $sql$'misconduct_entries', case when not own_report then coalesce((
    select jsonb_agg(jsonb_build_object('occurred_on', entry.occurred_on, 'comment', entry.comment, 'fraud', entry.fraud)
      order by entry.occurred_on desc, entry.recorded_at desc, entry.id)
    from public.journey_driver_misconduct entry
    where entry.driver_id = case when person.driver_key ~* '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$'
      then person.driver_key::uuid end
      and entry.occurred_on between year_start and last_day
  ), '[]'::jsonb) end,
    'staff_view', not own_report$sql$);
end;
$$;

notify pgrst, 'reload schema';
commit;
