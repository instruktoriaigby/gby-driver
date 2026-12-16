begin;

-- Reuse the same trip, amount, and fine validation for manual entry and imports.
alter function public.journey_payroll_save_line(uuid,uuid,numeric,numeric,numeric,jsonb)
  rename to journey_payroll_apply_line;
revoke all on function public.journey_payroll_apply_line(uuid,uuid,numeric,numeric,numeric,jsonb)
  from public, anon, authenticated;

do $$
declare
  definition text := pg_get_functiondef('public.journey_payroll_apply_line(uuid,uuid,numeric,numeric,numeric,jsonb)'::regprocedure);
  guard constant text := 'public.journey_payroll_is_manager(batch) is not true';
begin
  if strpos(definition, guard) = 0 then raise exception 'journey_payroll_line_source_changed'; end if;
  execute replace(definition, guard,
    '(public.journey_payroll_is_manager(batch) is not true and public.journey_payroll_can_manage(batch) is not true)');
end;
$$;

create function public.journey_payroll_save_line(
  p_id uuid, p_journey_id uuid, p_rate numeric, p_adr numeric, p_bonus numeric, p_fines jsonb
)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  if not exists (select from public.journey_payroll_batches b where b.id = p_id and public.journey_payroll_is_manager(b))
  then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  perform public.journey_payroll_apply_line(p_id, p_journey_id, p_rate, p_adr, p_bonus, p_fines);
end;
$$;

create function public.journey_payroll_workbook(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare batch public.journey_payroll_batches;
begin
  select * into batch from public.journey_payroll_batches where id = p_id and fleet = 'truck';
  if not found or public.journey_payroll_can_manage(batch) is not true then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if batch.completed_at is not null then raise exception 'payroll_workbook_closed'; end if;
  return jsonb_build_object(
    'rows', (select jsonb_agg(r - 'filled' - 'fines' order by ord)
      from jsonb_array_elements(public.journey_payroll_read(p_id)->'rows') with ordinality as item(r, ord)
      where not (r->>'filled')::boolean),
    'fines', (select coalesce(jsonb_agg(jsonb_build_object(
      'trip', f.journey_id, 'key', f.event_key, 'reviewed', f.reviewed_at, 'source', f.source_id,
      'date', f.occurred_on, 'reason', f.indicator, 'amount', f.amount_eur)
      order by f.journey_id, f.occurred_on, f.event_key), '[]'::jsonb)
      from public.journey_payroll_deductible_fines f
      where f.journey_id in (select (r->'journey'->>'id')::uuid
        from jsonb_array_elements(batch.reports) r where not (r ? 'payroll')))
  );
end;
$$;

create function public.journey_payroll_import_workbook(p_id uuid, p_lines jsonb)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  batch public.journey_payroll_batches;
  entry record;
  expected integer;
begin
  select * into batch from public.journey_payroll_batches where id = p_id and fleet = 'truck' for update;
  if not found or public.journey_payroll_can_manage(batch) is not true then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if batch.completed_at is not null then raise exception 'payroll_workbook_closed'; end if;
  if jsonb_typeof(p_lines) is distinct from 'array' then raise exception 'payroll_values'; end if;
  select count(*) into expected from jsonb_array_elements(batch.reports) r where not (r ? 'payroll');
  if jsonb_array_length(p_lines) <> expected
    or (select count(distinct value->>'id') from jsonb_array_elements(p_lines)) <> expected
  then raise exception 'payroll_workbook_rows'; end if;

  for entry in select * from jsonb_to_recordset(p_lines)
    as line(id uuid, rate numeric, adr numeric, bonus numeric, fines jsonb) order by id
  loop
    perform public.journey_payroll_apply_line(p_id, entry.id, entry.rate, entry.adr, entry.bonus, entry.fines);
  end loop;
end;
$$;

revoke all on function public.journey_payroll_save_line(uuid,uuid,numeric,numeric,numeric,jsonb),
  public.journey_payroll_workbook(uuid), public.journey_payroll_import_workbook(uuid,jsonb)
  from public, anon, authenticated;
grant execute on function public.journey_payroll_save_line(uuid,uuid,numeric,numeric,numeric,jsonb),
  public.journey_payroll_workbook(uuid), public.journey_payroll_import_workbook(uuid,jsonb) to authenticated;

notify pgrst, 'reload schema';
commit;
