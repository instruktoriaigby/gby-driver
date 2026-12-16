begin;

create or replace function public.save_created_staff_account()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  details jsonb := new.raw_app_meta_data->'gby_staff_account';
  account_role public.profiles.role%type;
  fleet public.profiles.transport_mode%type;
  profile_language public.profiles.lang%type;
  language_code text := coalesce(details->>'lang', 'lt');
  name text := nullif(btrim(details->>'full_name'), '');
  hire_date date;
begin
  if jsonb_typeof(details) is distinct from 'object' then return new; end if;
  if name is null or char_length(name) > 150
    or coalesce(details->>'role', '') not in ('driver', 'master_driver', 'instructor', 'truck_driver', 'truck_master_driver', 'truck_instructor')
    or coalesce(details->>'hired_on', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    or language_code not in ('lt', 'en', 'ru') then
    raise exception 'invalid_staff_account';
  end if;
  hire_date := (details->>'hired_on')::date;
  account_role := details->>'role';
  profile_language := language_code;
  fleet := case when left(account_role::text, 6) = 'truck_' then 'truck' else 'car_transporter' end;
  insert into public.profiles(id, full_name, email, role, transport_mode, lang)
  values (new.id, name, new.email, account_role, fleet, profile_language)
  on conflict (id) do update set full_name = excluded.full_name, email = excluded.email,
    role = excluded.role, transport_mode = excluded.transport_mode, lang = excluded.lang;
  insert into public.journey_account_employment(user_id, hired_on) values (new.id, hire_date);
  return new;
end;
$$;

commit;
