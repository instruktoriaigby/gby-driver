begin;

alter table public.journey_expenses
  add column document_photo_paths text[] not null default '{}';

create index journey_expense_document_paths on public.journey_expenses
  using gin (document_photo_paths) where cardinality(document_photo_paths) > 0;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('journey-expense-documents', 'journey-expense-documents', false, 1048576,
  array['image/jpeg', 'image/png', 'image/webp']);

create policy journey_expense_documents_insert on storage.objects for insert to authenticated
  with check (
    bucket_id = 'journey-expense-documents' and owner_id = (select auth.uid())::text
    and cardinality(storage.foldername(name)) = 2
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and (storage.foldername(name))[2] ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  );

create policy journey_expense_documents_select on storage.objects for select to authenticated
  using (
    bucket_id = 'journey-expense-documents'
    and (
      owner_id = (select auth.uid())::text
      or exists (
        select from public.journey_expenses e
        where cardinality(e.document_photo_paths) > 0
          and e.document_photo_paths @> array[storage.objects.name]
      )
    )
  );

create function public.journey_can_delete_expense_document(p_path text)
returns boolean language plpgsql security definer set search_path = ''
as $$
begin
  if (storage.foldername(p_path))[1] is distinct from auth.uid()::text or auth.uid() is null then
    return false;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('journey_expense_document:' || (storage.foldername(p_path))[2], 0));
  return not exists (
    select from public.journey_expenses e
    where cardinality(e.document_photo_paths) > 0 and e.document_photo_paths @> array[p_path]
  );
end;
$$;

revoke all on function public.journey_can_delete_expense_document(text) from public, anon, authenticated;
grant execute on function public.journey_can_delete_expense_document(text) to authenticated;

create policy journey_expense_documents_delete on storage.objects for delete to authenticated
  using (
    bucket_id = 'journey-expense-documents' and owner_id = (select auth.uid())::text
    and public.journey_can_delete_expense_document(name)
  );

create function public.journey_add_expense(
  p_id uuid, p_journey_id uuid, p_type text, p_description text, p_payment text,
  p_liters numeric, p_amount numeric, p_currency text, p_country text, p_photos text[]
)
returns public.journey_expenses language plpgsql security definer set search_path = ''
as $$
declare
  v_driver uuid := auth.uid();
  v_journey public.journey_sheets;
  v_expense public.journey_expenses;
  v_photos text[] := coalesce(p_photos, '{}');
begin
  if public.journey_driver_name() is null then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  select * into v_journey
    from public.journey_sheets where id = p_journey_id and driver_id = v_driver for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  select * into v_expense from public.journey_expenses where id = p_id and journey_id = p_journey_id;
  if found then return v_expense; end if;
  if v_journey.ended_at is not null then raise exception 'journey_closed'; end if;

  if p_payment = 'personal' then
    if cardinality(v_photos) = 0 then raise exception 'journey_expense_document_required'; end if;
    perform pg_advisory_xact_lock(hashtextextended('journey_expense_document:' || p_id::text, 0));
    if cardinality(v_photos) <> (
      select count(*) from storage.objects o
      where o.bucket_id = 'journey-expense-documents' and o.owner_id = v_driver::text
        and o.name = any (v_photos)
        and storage.foldername(o.name) = array[v_driver::text, p_id::text]
    ) then
      raise exception 'journey_expense_document_invalid';
    end if;
  elsif cardinality(v_photos) > 0 then
    raise exception 'journey_expense_document_invalid';
  end if;

  insert into public.journey_expenses (
    id, journey_id, expense_type, description, payment_method, quantity_liters, amount, currency, country,
    document_photo_paths
  ) values (
    p_id, p_journey_id, p_type, nullif(btrim(p_description), ''), p_payment, p_liters, p_amount, p_currency, p_country,
    v_photos
  )
  returning * into v_expense;
  return v_expense;
end;
$$;

create or replace function public.journey_add_expense(
  p_id uuid, p_journey_id uuid, p_type text, p_description text, p_payment text,
  p_liters numeric, p_amount numeric, p_currency text, p_country text
)
returns public.journey_expenses language sql security definer set search_path = ''
as $$
  select public.journey_add_expense(
    p_id, p_journey_id, p_type, p_description, p_payment, p_liters, p_amount, p_currency, p_country, '{}'::text[]
  )
$$;

revoke all on function public.journey_add_expense(uuid, uuid, text, text, text, numeric, numeric, text, text, text[])
  from public, anon, authenticated;
grant execute on function public.journey_add_expense(uuid, uuid, text, text, text, numeric, numeric, text, text, text[])
  to authenticated;

notify pgrst, 'reload schema';
commit;
