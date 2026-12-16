begin;

create function public.journey_admin_delete_expense(p_id uuid, p_expected jsonb)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  expense public.journey_expenses;
begin
  select entry.* into expense
  from public.journey_expenses entry
  join public.journey_sheets journey on journey.id = entry.journey_id
  where entry.id = p_id and public.journey_report_editable(journey)
  for share of journey for update of entry;
  if not found then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;

  if jsonb_typeof(p_expected) is distinct from 'object'
    or (to_jsonb(expense) - 'recorded_at' - 'approved_at')
      is distinct from (p_expected - 'recorded_at' - 'approved_at')
    or expense.recorded_at is distinct from (p_expected->>'recorded_at')::timestamptz
    or expense.approved_at is distinct from (p_expected->>'approved_at')::timestamptz then
    raise exception 'journey_edit_conflict';
  end if;

  delete from public.journey_expenses where id = expense.id;
  return expense.journey_id;
end;
$$;

revoke all on function public.journey_admin_delete_expense(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.journey_admin_delete_expense(uuid, jsonb) to authenticated;

notify pgrst, 'reload schema';
commit;
