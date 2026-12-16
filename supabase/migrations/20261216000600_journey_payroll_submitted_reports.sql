begin;

create function public.journey_payroll_submitted_reports(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare batch public.journey_payroll_batches;
begin
  select * into batch from public.journey_payroll_batches where id = p_id and fleet = 'truck';
  if not found or public.journey_payroll_can_manage(batch) is not true then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if batch.completed_at is null then raise exception 'payroll_incomplete'; end if;

  return coalesce((
    select jsonb_agg((r - 'payroll') || jsonb_build_object(
      'payroll', (r->'payroll') - array['fine_decisions', 'filled_by']) order by ord)
    from jsonb_array_elements(batch.reports) with ordinality as item(r, ord)
    where r ? 'payroll'
  ), '[]'::jsonb);
end;
$$;

revoke all on function public.journey_payroll_submitted_reports(uuid) from public, anon, authenticated;
grant execute on function public.journey_payroll_submitted_reports(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
