begin;

alter table public.journey_sheets
  add column report_approved_at timestamptz,
  add column report_approved_by uuid,
  add constraint journey_report_approval_valid check (
    (report_approved_at is null and report_approved_by is null)
    or (ended_at is not null and report_approved_at is not null and report_approved_by is not null)
  );

create function public.journey_approve_report(p_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  journey public.journey_sheets;
begin
  select j.* into journey from public.journey_sheets j
  where j.id = p_id and public.journey_report_editable(j) for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if journey.ended_at is null then raise exception 'journey_report_must_be_closed'; end if;
  if journey.report_approved_at is not null then return; end if;

  update public.journey_sheets
  set report_approved_at = clock_timestamp(), report_approved_by = auth.uid()
  where id = journey.id;
end;
$$;

revoke all on function public.journey_approve_report(uuid) from public, anon, authenticated;
grant execute on function public.journey_approve_report(uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
