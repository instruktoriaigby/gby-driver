begin;

create or replace view public.journey_incident_history as
select j.id as journey_id, counts.kind, events.occurred_on, events.quantity,
  events.indicator, events.comment, events.recorded_date,
  case when events.reported_driver_key = public.journey_incident_driver_key(regexp_replace(btrim(j.driver_name), '_[0-9]{4}$', ''))
      or (
        events.reported_driver_key = public.journey_incident_driver_key(regexp_replace(btrim(j.co_driver_name), '_[0-9]{4}$', ''))
        and not exists (
          select from public.journey_drivers d where d.journey_id = j.id and d.driver_id is distinct from j.driver_id
        )
      )
      or exists (
        select from public.journey_drivers d where d.journey_id = j.id
          and events.reported_driver_key = public.journey_incident_driver_key(regexp_replace(btrim(d.driver_name), '_[0-9]{4}$', ''))
      ) then events.reported_driver_key end as driver_name_key,
  events.claim_status, events.loading_place, events.unloading_place, events.source_id, events.client
from public.journey_sheets j
cross join lateral (values
  ('fuel_theft', j.fuel_theft_count),
  ('traffic_accident', j.traffic_accident_count),
  ('cargo_damage', j.cargo_defect_count)
) counts(kind, quantity)
cross join lateral (
  with imported as materialized (
    select i.occurred_on, i.indicator, i.comment, i.reported_driver, i.claim_status, i.loading_place, i.unloading_place, i.source_id
    from public.journey_imported_incidents i
    where i.journey_id = j.id and i.incident_type = counts.kind
    order by i.occurred_on desc, i.source, i.source_id
    limit greatest(0, counts.quantity)
  ), remaining as (
    select counts.quantity - (select count(*) from imported) as quantity,
      (coalesce(j.ended_at, j.started_at) at time zone 'Europe/Vilnius')::date as trip_date
  ), manual as materialized (
    select d.details, r.trip_date
    from remaining r
    cross join lateral jsonb_array_elements(coalesce(j.incident_details->counts.kind, '[]'::jsonb))
      with ordinality d(details, position)
    where d.position <= r.quantity
  )
  select i.occurred_on, 1::bigint as quantity, i.indicator, i.comment, true as recorded_date,
    public.journey_incident_driver_key(regexp_replace(btrim(i.reported_driver), '_[0-9]{4}$', '')) as reported_driver_key,
    i.claim_status, i.loading_place, i.unloading_place, i.source_id, null::text as client
  from imported i
  union all
  select coalesce((m.details->>'date')::date, m.trip_date),
    1::bigint, m.details->>'indicator', m.details->>'comment', m.details->>'date' is not null, null, null, null, null, null,
    case when counts.kind = 'cargo_damage' then m.details->>'client' end
  from manual m
  union all
  select r.trip_date, undocumented.quantity, null, null, false, null, null, null, null, null, null::text
  from remaining r cross join lateral (select r.quantity - (select count(*) from manual) as quantity) undocumented
  where undocumented.quantity > 0
) events
where counts.quantity > 0;

do $$
declare
  save_definition text := pg_get_functiondef(
    'public.journey_save_incidents_with_details(uuid,integer,integer,integer,numeric,jsonb,jsonb,jsonb)'::regprocedure
  );
  dossier_definition text := pg_get_functiondef(
    'public.journey_driver_dossier_report(uuid,uuid,text,boolean,integer,text)'::regprocedure
  );
  comment_validation constant text := $body$or char_length(d.value->>'comment') > 1000$body$;
  client_validation constant text := $body$or (item.kind = 'cargo_damage' and d.value ? 'client'
        and (jsonb_typeof(d.value->'client') is distinct from 'string' or char_length(d.value->>'client') > 150))$body$;
  normalized_comment constant text := $body$'comment', nullif(btrim(d.value->>'comment'), '')$body$;
  normalized_client constant text := $body$'client', case when item.kind = 'cargo_damage' then nullif(btrim(d.value->>'client'), '') end$body$;
  source_field constant text := 'case when not own_report then h.source_id end as source_id';
  client_field constant text := 'case when not own_report then h.client end as client';
begin
  if strpos(save_definition, client_validation) = 0 or strpos(save_definition, normalized_client) = 0 then
    if strpos(save_definition, comment_validation) = 0 or strpos(save_definition, normalized_comment) = 0 then
      raise exception 'journey_incident_client_save_fields_not_found';
    end if;
    execute replace(
      replace(save_definition, comment_validation, comment_validation || E'\n      ' || client_validation),
      normalized_comment, normalized_comment || E',\n      ' || normalized_client
    );
  end if;
  if strpos(dossier_definition, client_field) = 0 then
    if strpos(dossier_definition, source_field) = 0 then
      raise exception 'journey_dossier_incident_client_field_not_found';
    end if;
    execute replace(dossier_definition, source_field, source_field || E',\n      ' || client_field);
  end if;
end;
$$;

notify pgrst, 'reload schema';
commit;
