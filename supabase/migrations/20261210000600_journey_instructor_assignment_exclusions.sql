begin;

create table public.journey_instructor_assignment_exclusions (
  instructor_id uuid primary key references auth.users(id) on delete cascade
);
alter table public.journey_instructor_assignment_exclusions enable row level security;
revoke all on public.journey_instructor_assignment_exclusions from public, anon, authenticated;

insert into public.journey_instructor_assignment_exclusions (instructor_id)
select p.id from public.profiles p
where lower(btrim(p.full_name)) in ('audrius šerpytis', 'ernestas jankus')
  and p.role::text in ('instructor', 'truck_instructor');

create function public.journey_instructor_assignment_allowed(p_id uuid)
returns boolean language sql stable set search_path = ''
as $$
  select not exists (
    select from public.journey_instructor_assignment_exclusions e where e.instructor_id = p_id
  )
$$;

create or replace function public.journey_routed_instructor(p_mode text, p_driver uuid)
returns uuid language sql stable set search_path = ''
as $$
  select p.id
  from (select 1 as priority, c.instructor_id from public.journey_approval_contacts c where c.driver_id = p_driver
    union all
    select 2, f.instructor_id from public.journey_fleet_instructors f where f.mode = p_mode) routes
  join public.profiles p on p.id = routes.instructor_id
  where p.id is distinct from p_driver and p.is_active is distinct from false
    and p.role::text = case p_mode when 'car_transporter' then 'instructor' when 'truck' then 'truck_instructor' end
    and public.journey_instructor_assignment_allowed(p.id)
  order by routes.priority
  limit 1
$$;

create or replace function public.journey_approval_contact_routes(p_mode text)
returns jsonb language sql stable security definer set search_path = ''
as $$
  with options as (select public.journey_approval_contact_options(p_mode) as data)
  select data || jsonb_build_object(
    'instructors', coalesce((
      select jsonb_agg(item order by position)
      from jsonb_array_elements(data->'instructors') with ordinality as i(item, position)
      where public.journey_instructor_assignment_allowed((item->>'id')::uuid)
    ), '[]'::jsonb),
    'drivers', coalesce((
      select jsonb_agg(case when public.journey_instructor_assignment_allowed((item->>'instructor_id')::uuid)
        then item else item || jsonb_build_object('instructor_id', null) end order by position)
      from jsonb_array_elements(data->'drivers') with ordinality as d(item, position)
    ), '[]'::jsonb),
    'fleet_instructor_id', (select instructor_id from public.journey_fleet_instructors
      where mode = p_mode and public.journey_instructor_assignment_allowed(instructor_id)))
  from options
$$;

create function public.journey_check_instructor_assignment()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if not public.journey_instructor_assignment_allowed(new.instructor_id) then
    raise exception 'journey_invalid_approval_contacts';
  end if;
  return new;
end;
$$;

create trigger journey_check_instructor_assignment before insert or update of instructor_id
on public.journey_approval_contacts for each row execute function public.journey_check_instructor_assignment();
create trigger journey_check_fleet_instructor_assignment before insert or update of instructor_id
on public.journey_fleet_instructors for each row execute function public.journey_check_instructor_assignment();

revoke all on function public.journey_instructor_assignment_allowed(uuid), public.journey_check_instructor_assignment()
  from public, anon, authenticated;

commit;
