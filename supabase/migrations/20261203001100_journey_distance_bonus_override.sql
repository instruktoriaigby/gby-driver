begin;

alter table public.journey_bonuses
  alter column distance_bonus drop not null,
  alter column distance_bonus drop default;

-- The previous automatic calculation did not use the stored default zero.
update public.journey_bonuses set distance_bonus = null where distance_bonus = 0;

create or replace function public.journey_read_bonuses(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
begin
  if not exists (select from public.journey_sheets j where j.id = p_id and public.journey_report_editable(j)) then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  return coalesce((select to_jsonb(b) - 'journey_id' from public.journey_bonuses b where b.journey_id = p_id),
    '{"eco_daily":null,"distance_bonus":null,"incentive_bonus":0,"manager_bonus":0}'::jsonb);
end;
$$;

create or replace function public.journey_save_bonuses(p_id uuid, p_expected jsonb, p_bonuses jsonb)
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
  if num_nonnulls(values_to_save.incentive_bonus, values_to_save.manager_bonus) <> 2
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

create or replace function public.journey_bonus_summary(public.journey_sheets)
returns jsonb language sql stable security definer set search_path = ''
as $$
  select case when public.journey_assigned_to_me(($1).id) or public.journey_can_review_trip(($1).id) then
    (select jsonb_build_object('eco_daily', b.eco_daily, 'distance_bonus', b.distance_bonus, 'other_bonus_total', b.incentive_bonus + b.manager_bonus)
     from public.journey_bonuses b where b.journey_id = ($1).id)
  end
$$;

notify pgrst, 'reload schema';
commit;
