begin;

create table public.journey_toyota_audit_register (
  singleton boolean primary key default true check (singleton),
  events jsonb not null
);
alter table public.journey_toyota_audit_register enable row level security;
revoke all on public.journey_toyota_audit_register from public, anon, authenticated;

create function public.journey_match_toyota_audits(p_rows jsonb)
returns table (
  row_no integer, event_date date, plate text, kind text, comment text, place text,
  journey_id uuid, match_count bigint
)
language sql stable set search_path = ''
as $$
  select r.row_no, r.event_date, r.plate, r.kind, r.comment, r.place,
    case when matched.count = 1 then matched.id end, matched.count
  from jsonb_to_recordset(p_rows) r(row_no integer, event_date date, plate text, kind text, comment text, place text)
  cross join lateral (
    select count(*) as count, min(j.id::text)::uuid as id
    from public.journey_sheets j
    where j.truck_number = r.plate
      and public.journey_approval_mode(j) = 'car_transporter'
      and r.event_date between (j.started_at at time zone 'Europe/Vilnius')::date
        and coalesce((j.ended_at at time zone 'Europe/Vilnius')::date,
          (statement_timestamp() at time zone 'Europe/Vilnius')::date)
  ) matched
$$;

create view public.journey_toyota_audits as
select m.row_no, m.event_date, m.plate, m.kind, m.comment, m.place, m.journey_id
from public.journey_toyota_audit_register r
cross join lateral public.journey_match_toyota_audits(r.events) m
where m.journey_id is not null;

create function public.journey_import_toyota_audits(p_rows jsonb, p_apply boolean)
returns jsonb language plpgsql security definer set search_path = ''
as $$
begin
  if not ('car_transporter' = any (public.journey_report_modes())) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or p_apply is null then
    raise exception 'journey_invalid_import';
  end if;
  if jsonb_array_length(p_rows) not between 1 and 5000 or exists (
    select from jsonb_to_recordset(p_rows) r(row_no integer, event_date date, plate text, kind text, comment text, place text)
    where num_nonnulls(r.row_no, r.event_date, r.plate, r.kind) <> 4 or r.row_no < 2
      or not isfinite(r.event_date) or r.event_date > (now() at time zone 'Europe/Vilnius')::date
      or r.plate !~ '^[A-Z0-9]{2,20}$' or r.kind not in ('driver_block', 'truck_block', 'warning')
      or char_length(r.comment) > 1000 or char_length(r.place) > 250
  ) or exists (
    select from jsonb_to_recordset(p_rows) r(event_date date, plate text, kind text, comment text, place text)
    group by r.event_date, r.plate, r.kind, r.comment, r.place having count(*) > 1
  ) then raise exception 'journey_invalid_import'; end if;

  if p_apply then
    insert into public.journey_toyota_audit_register (events) values (p_rows)
    on conflict (singleton) do update set events = excluded.events;
  end if;
  return (
    select jsonb_agg(jsonb_build_object(
      'source_row', m.row_no, 'source_id', m.event_date::text || ' · ' || m.plate,
      'result', case when m.match_count = 1 then case when p_apply then 'imported' else 'ready' end
        when m.match_count > 1 then 'multiple_trips' else 'audit_no_trip' end
    ) order by m.row_no)
    from public.journey_match_toyota_audits(p_rows) m
  );
end;
$$;

create function public.journey_trip_toyota_audits(p_journey_id uuid)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'date', a.event_date, 'kind', a.kind, 'comment', a.comment, 'place', a.place
  ) order by a.event_date desc, a.row_no), '[]'::jsonb)
  from public.journey_sheets j join public.journey_toyota_audits a on a.journey_id = j.id
  where j.id = p_journey_id and (
    public.journey_report_editable(j) or (
      public.journey_driver_name() is not null and (
        j.driver_id = auth.uid() or exists (
          select from public.journey_drivers d where d.journey_id = j.id and d.driver_id = auth.uid()
        )
      )
    )
  )
$$;

revoke all on public.journey_toyota_audits from public, anon, authenticated;
revoke all on function public.journey_match_toyota_audits(jsonb),
  public.journey_import_toyota_audits(jsonb,boolean), public.journey_trip_toyota_audits(uuid)
  from public, anon, authenticated;
grant execute on function public.journey_import_toyota_audits(jsonb,boolean),
  public.journey_trip_toyota_audits(uuid) to authenticated;

do $$
declare
  rating text := pg_get_functiondef('public.journey_driver_rating_data(date,text,integer,text[])'::regprocedure);
  block_count constant text := 'coalesce(b.quantity, 0) as blocks,';
  audit_count constant text := $sql$greatest(coalesce(b.quantity, 0), coalesce(a.blocks, 0)) as blocks,
      coalesce(b.quantity, 0) as manual_blocks, coalesce(a.blocks, 0) as audit_blocks,
      coalesce(a.warnings, 0) as audit_warnings,$sql$;
  block_join constant text := 'left join public.journey_rating_blocks b on b.journey_id = t.id';
  audit_join constant text := $sql$left join (
      select journey_id, count(*) filter (where kind <> 'warning')::integer as blocks,
        count(*) filter (where kind = 'warning')::integer as warnings
      from public.journey_toyota_audits group by journey_id
    ) a on a.journey_id = t.id$sql$;
  trip_block constant text := 't.calendar_days, t.blocks,';
  trip_fields constant text := $sql$t.calendar_days, t.blocks, t.manual_blocks, t.audit_blocks, t.audit_warnings,$sql$;
  block_json constant text := $sql$'blocks', t.blocks,$sql$;
  audit_json constant text := $sql$'blocks', t.blocks, 'manual_blocks', t.manual_blocks,
      'audit_blocks', t.audit_blocks, 'audit_warnings', t.audit_warnings,$sql$;
begin
  if strpos(rating, block_count) = 0 or strpos(rating, block_join) = 0
    or strpos(rating, trip_block) = 0 or strpos(rating, block_json) = 0 then
    raise exception 'journey_toyota_rating_source_not_found';
  end if;
  rating := replace(rating, block_count, audit_count);
  rating := replace(rating, block_join, block_join || E'\n    ' || audit_join);
  rating := replace(rating, trip_block, trip_fields);
  execute replace(rating, block_json, audit_json);
end;
$$;

notify pgrst, 'reload schema';
commit;
