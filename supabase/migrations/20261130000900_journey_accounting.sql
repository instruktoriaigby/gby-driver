begin;

create table public.journey_bonuses (
  journey_id uuid primary key references public.journey_sheets(id),
  eco_daily numeric(10,2) not null default 0,
  distance_bonus numeric(10,2) not null default 0 check (distance_bonus >= 0),
  incentive_bonus numeric(10,2) not null default 0 check (incentive_bonus >= 0),
  manager_bonus numeric(10,2) not null default 0 check (manager_bonus >= 0)
);
alter table public.journey_bonuses enable row level security;
revoke all on public.journey_bonuses from public, anon, authenticated;

create function public.journey_read_bonuses(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
begin
  if not exists (select from public.journey_sheets j where j.id = p_id and public.journey_report_editable(j)) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  return coalesce((select to_jsonb(b) - 'journey_id' from public.journey_bonuses b where b.journey_id = p_id),
    '{"eco_daily":0,"distance_bonus":0,"incentive_bonus":0,"manager_bonus":0}'::jsonb);
end;
$$;

create function public.journey_save_bonuses(p_id uuid, p_expected jsonb, p_bonuses jsonb)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  values_to_save public.journey_bonuses;
begin
  perform 1 from public.journey_sheets j where j.id = p_id and public.journey_report_editable(j) for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if public.journey_read_bonuses(p_id) is distinct from p_expected then
    raise exception 'journey_edit_conflict';
  end if;
  if jsonb_typeof(p_bonuses) is distinct from 'object'
    or p_bonuses - array['eco_daily','distance_bonus','incentive_bonus','manager_bonus'] <> '{}'::jsonb then
    raise exception 'journey_invalid_bonuses';
  end if;
  values_to_save := jsonb_populate_record(null::public.journey_bonuses, p_bonuses);
  if num_nonnulls(values_to_save.eco_daily, values_to_save.distance_bonus, values_to_save.incentive_bonus,
       values_to_save.manager_bonus) <> 4
    or values_to_save.eco_daily not between -99999999.99 and 99999999.99
    or values_to_save.distance_bonus not between 0 and 99999999.99
    or values_to_save.incentive_bonus not between 0 and 99999999.99
    or values_to_save.manager_bonus not between 0 and 99999999.99 then
    raise exception 'journey_invalid_bonuses';
  end if;
  insert into public.journey_bonuses (journey_id, eco_daily, distance_bonus, incentive_bonus, manager_bonus)
  values (p_id, values_to_save.eco_daily, values_to_save.distance_bonus, values_to_save.incentive_bonus, values_to_save.manager_bonus)
  on conflict (journey_id) do update set
    eco_daily = excluded.eco_daily, distance_bonus = excluded.distance_bonus,
    incentive_bonus = excluded.incentive_bonus, manager_bonus = excluded.manager_bonus;
end;
$$;

create function public.journey_accounting_rows(p_ids uuid[])
returns table (journey jsonb, secondary_driver text, work_days integer, bonuses jsonb, expenses jsonb)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if cardinality(public.journey_report_modes()) = 0 then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  return query
  select to_jsonb(j) || jsonb_build_object('transport_mode', public.journey_approval_mode(j)),
    coalesce((select d.driver_name from public.journey_drivers d
      where d.journey_id = j.id and d.driver_id <> j.driver_id order by d.driver_id limit 1), j.co_driver_name),
    greatest(0, (j.ended_at at time zone 'Europe/Vilnius')::date - (j.started_at at time zone 'Europe/Vilnius')::date + 1),
    to_jsonb(b) - 'journey_id',
    coalesce(items.expenses, '[]'::jsonb)
  from public.journey_sheets j
  left join public.journey_bonuses b on b.journey_id = j.id
  cross join lateral (
    select jsonb_agg(jsonb_build_object(
      'expense_type', e.expense_type, 'description', e.description, 'payment_method', e.payment_method,
      'quantity_liters', e.quantity_liters, 'amount', e.amount, 'currency', e.currency, 'country', e.country,
      'recorded_at', e.recorded_at, 'recorded_by_name', d.driver_name, 'approval_decision', e.approval_decision,
      'compensated_amount', e.compensated_amount
    ) order by e.recorded_at, e.id) as expenses
    from public.journey_expenses e left join public.journey_drivers d on d.journey_id = e.journey_id and d.driver_id = e.recorded_by
    where e.journey_id = j.id and e.recorded_at <= j.ended_at
  ) items
  where j.id = any (p_ids) and j.ended_at is not null and public.journey_report_editable(j)
  order by j.ended_at desc, j.id desc;
end;
$$;

revoke all on function public.journey_read_bonuses(uuid), public.journey_save_bonuses(uuid, jsonb, jsonb),
  public.journey_accounting_rows(uuid[]) from public, anon, authenticated;
grant execute on function public.journey_read_bonuses(uuid), public.journey_save_bonuses(uuid, jsonb, jsonb),
  public.journey_accounting_rows(uuid[]) to authenticated;

notify pgrst, 'reload schema';
commit;
