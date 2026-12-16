begin;

alter table public.journey_expenses
  add column approval_manager_id uuid references public.managers(id);

create function public.journey_add_expense(
  p_id uuid, p_journey_id uuid, p_type text, p_description text, p_payment text,
  p_liters numeric, p_amount numeric, p_currency text, p_country text, p_photos text[], p_manager_id uuid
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
    from public.journey_sheets where id = p_journey_id and public.journey_assigned_to_me(p_journey_id) for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  select * into v_expense from public.journey_expenses where id = p_id and journey_id = p_journey_id and recorded_by = v_driver;
  if found then return v_expense; end if;
  if v_journey.ended_at is not null then raise exception 'journey_closed'; end if;

  if p_payment = 'personal' and p_type <> 'fine' then
    if not exists (
      select from public.managers m where m.id = p_manager_id and m.is_active is distinct from false
        and m.transport_mode = public.journey_approval_mode(v_journey)
    ) then raise exception 'journey_expense_manager_required'; end if;
  else
    p_manager_id := null;
  end if;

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
    document_photo_paths, approval_manager_id
  ) values (
    p_id, p_journey_id, p_type, nullif(btrim(p_description), ''), p_payment, p_liters, p_amount, p_currency, p_country,
    v_photos, p_manager_id
  )
  returning * into v_expense;
  return v_expense;
end;
$$;

create or replace function public.journey_add_expense(
  p_id uuid, p_journey_id uuid, p_type text, p_description text, p_payment text,
  p_liters numeric, p_amount numeric, p_currency text, p_country text, p_photos text[]
)
returns public.journey_expenses language sql security definer set search_path = ''
as $$
  select public.journey_add_expense(
    p_id, p_journey_id, p_type, p_description, p_payment, p_liters, p_amount, p_currency, p_country, p_photos, null::uuid
  )
$$;

revoke all on function public.journey_add_expense(uuid, uuid, text, text, text, numeric, numeric, text, text, text[], uuid)
  from public, anon, authenticated;
grant execute on function public.journey_add_expense(uuid, uuid, text, text, text, numeric, numeric, text, text, text[], uuid)
  to authenticated;

create function public.journey_set_approval_instructor(p_driver uuid, p_instructor uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  driver_mode text;
begin
  if not public.journey_is_admin() then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  select public.journey_contact_driver_mode(p.role::text) into driver_mode
  from public.profiles p where p.id = p_driver and p.is_active is distinct from false;
  if driver_mode is null or (p_instructor is not null and (p_instructor = p_driver or not exists (
    select from public.profiles p join auth.users u on u.id = p.id
    where p.id = p_instructor and p.is_active is distinct from false and nullif(btrim(u.email), '') is not null
      and p.role::text = case driver_mode when 'car_transporter' then 'instructor' when 'truck' then 'truck_instructor' end
  ))) then raise exception 'journey_invalid_approval_contacts'; end if;
  insert into public.journey_approval_contacts (driver_id, instructor_id) values (p_driver, p_instructor)
  on conflict (driver_id) do update set instructor_id = excluded.instructor_id;
end;
$$;

revoke all on function public.journey_set_approval_instructor(uuid, uuid) from public, anon, authenticated;
grant execute on function public.journey_set_approval_instructor(uuid, uuid) to authenticated;

create or replace function public.journey_claim_approval_mail()
returns table (id uuid, lease uuid, kind text, recipient text)
language sql volatile security definer set search_path = ''
as $$
  with due as (
    select q.id, target.email as recipient
    from public.journey_approval_mail q
    join public.journey_sheets j on j.id = q.journey_id
    left join public.journey_approval_contacts c on c.driver_id = q.driver_id
    left join public.journey_expenses e on e.id = q.source_id and q.kind = 'personal_expense'
    left join public.managers m on q.kind = 'personal_expense'
      and m.id::text = coalesce(e.approval_manager_id::text, c.manager_id)
      and m.is_active is distinct from false and m.transport_mode = public.journey_approval_mode(j)
    left join public.journey_manager_approvers a on a.manager_id = m.id::text
    left join public.profiles p on p.id = case when q.kind = 'personal_expense' then a.user_id else c.instructor_id end
      and p.is_active is distinct from false and p.id <> q.driver_id
    left join auth.users u on u.id = p.id
    left join auth.users driver on driver.id = q.driver_id
    cross join lateral (
      select case
        when q.kind = 'personal_expense' then coalesce(nullif(btrim(m.email), ''), nullif(btrim(u.email), ''))
        when p.role::text = case public.journey_approval_mode(j) when 'car_transporter' then 'instructor'
          when 'truck' then 'truck_instructor' end then nullif(btrim(u.email), '')
      end as email
    ) target
    where q.sent_at is null and q.cancelled_at is null and q.failed_at is null and q.attempts < 7
      and q.available_at <= statement_timestamp()
      and target.email ~ '^[^[:space:]@,;<>]+@[^[:space:]@,;<>]+$'
      and lower(target.email) is distinct from lower(driver.email)
    order by q.available_at, q.id
    limit 5 for update of q skip locked
  )
  update public.journey_approval_mail q
  set lease = gen_random_uuid(), available_at = clock_timestamp() + interval '2 minutes', attempts = q.attempts + 1
  from due where due.id = q.id
  returning q.id, q.lease, q.kind, due.recipient
$$;

notify pgrst, 'reload schema';
commit;
