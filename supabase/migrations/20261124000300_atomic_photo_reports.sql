begin;

create function public.submit_defect_report(p_report jsonb, p_photos jsonb)
returns void language plpgsql security invoker set search_path = ''
as $$
declare
  saved_id public.defects.id%type;
  required_categories text[] := array['far', 'close', 'document'];
begin
  if p_report->>'transport_mode' is distinct from 'truck' then
    required_categories := array_append(required_categories, 'vin');
  end if;
  if exists (
    select from unnest(required_categories) as required(category)
    where not exists (
      select from jsonb_array_elements(p_photos) as photo(entry)
      where photo.entry->>'category' = required.category
    )
  ) then
    raise exception 'defect_photos_required';
  end if;

  insert into public.defects (
    driver_id, driver_name, transport_mode, manager_id, manager_name, cmr_number, truck_number, stage,
    loading_place, unloading_place, defect_location, vin_number, damage_type, cargo_type, explanation
  )
  select
    r.driver_id, r.driver_name, r.transport_mode, r.manager_id, r.manager_name, r.cmr_number,
    r.truck_number, r.stage, r.loading_place, r.unloading_place, r.defect_location, r.vin_number,
    r.damage_type, r.cargo_type, r.explanation
  from jsonb_populate_record(null::public.defects, p_report) r
  returning id into saved_id;

  insert into public.defect_photos (
    defect_id, category, file_path, file_name, mime_type, size_bytes, uploaded_by
  )
  select saved_id, p.category, p.file_path, p.file_name, p.mime_type, p.size_bytes, auth.uid()
  from jsonb_populate_recordset(null::public.defect_photos, p_photos) p;
end;
$$;

create function public.submit_truck_acceptance_report(p_report jsonb, p_photos jsonb)
returns void language plpgsql security invoker set search_path = ''
as $$
declare
  saved_id public.truck_acceptance_reports.id%type;
begin
  insert into public.truck_acceptance_reports (
    created_by, driver_id, report_date, driver_name, truck_number, trailer_type, client,
    front_left_pressure, front_right_pressure, lazy_left_pressure, lazy_right_pressure,
    drive_outer_left_pressure, drive_inner_left_pressure, drive_inner_right_pressure,
    drive_outer_right_pressure, trailer_axle_1_type, trailer_axle_1_left_outer,
    trailer_axle_1_left_inner, trailer_axle_1_right_inner, trailer_axle_1_right_outer,
    trailer_axle_2_type, trailer_axle_2_left_outer, trailer_axle_2_left_inner,
    trailer_axle_2_right_inner, trailer_axle_2_right_outer, trailer_axle_3_type,
    trailer_axle_3_left_outer, trailer_axle_3_left_inner, trailer_axle_3_right_inner,
    trailer_axle_3_right_outer, platform_condition, platform_order, safety_fences_condition,
    straps_condition, work_inventory_condition, fastening_condition, exterior_cleanliness,
    windshield_condition, lights_condition, notes, status
  )
  select
    r.created_by, r.driver_id, r.report_date, r.driver_name, r.truck_number, r.trailer_type, r.client,
    r.front_left_pressure, r.front_right_pressure, r.lazy_left_pressure, r.lazy_right_pressure,
    r.drive_outer_left_pressure, r.drive_inner_left_pressure, r.drive_inner_right_pressure,
    r.drive_outer_right_pressure, r.trailer_axle_1_type, r.trailer_axle_1_left_outer,
    r.trailer_axle_1_left_inner, r.trailer_axle_1_right_inner, r.trailer_axle_1_right_outer,
    r.trailer_axle_2_type, r.trailer_axle_2_left_outer, r.trailer_axle_2_left_inner,
    r.trailer_axle_2_right_inner, r.trailer_axle_2_right_outer, r.trailer_axle_3_type,
    r.trailer_axle_3_left_outer, r.trailer_axle_3_left_inner, r.trailer_axle_3_right_inner,
    r.trailer_axle_3_right_outer, r.platform_condition, r.platform_order, r.safety_fences_condition,
    r.straps_condition, r.work_inventory_condition, r.fastening_condition, r.exterior_cleanliness,
    r.windshield_condition, r.lights_condition, r.notes, r.status
  from jsonb_populate_record(null::public.truck_acceptance_reports, p_report) r
  returning id into saved_id;

  if jsonb_array_length(p_photos) > 0 then
    insert into public.truck_acceptance_photos (
      report_id, category, file_path, file_name, mime_type, size_bytes, uploaded_by
    )
    select saved_id, p.category, p.file_path, p.file_name, p.mime_type, p.size_bytes, auth.uid()
    from jsonb_populate_recordset(null::public.truck_acceptance_photos, p_photos) p;
  end if;
end;
$$;

create function public.submit_loading_scheme(
  p_scheme_id text, p_report jsonb, p_cars jsonb, p_photos jsonb
)
returns void language plpgsql security invoker set search_path = ''
as $$
declare
  saved_id public.loading_scheme_tasks.id%type;
  input public.loading_scheme_tasks := jsonb_populate_record(null::public.loading_scheme_tasks, p_report);
begin
  if p_scheme_id is null then
    insert into public.loading_scheme_tasks (
      source_task_id, client, loading_place, destination, carrier_type, scheme_description,
      master_driver_comment, status, transport_mode, submitted_by, submitted_at, updated_at, created_by
    )
    select
      r.source_task_id, r.client, r.loading_place, r.destination, r.carrier_type, r.scheme_description,
      r.master_driver_comment, r.status, r.transport_mode, r.submitted_by, r.submitted_at, r.updated_at,
      r.created_by
    from jsonb_populate_record(null::public.loading_scheme_tasks, p_report || jsonb_build_object('created_by', auth.uid())) r
    returning id into saved_id;
  else
    update public.loading_scheme_tasks s set
      source_task_id = input.source_task_id,
      client = input.client,
      loading_place = input.loading_place,
      destination = input.destination,
      carrier_type = input.carrier_type,
      scheme_description = input.scheme_description,
      master_driver_comment = input.master_driver_comment,
      status = input.status,
      transport_mode = input.transport_mode,
      submitted_by = input.submitted_by,
      submitted_at = input.submitted_at,
      updated_at = input.updated_at
    where s.id::text = p_scheme_id and s.transport_mode = input.transport_mode
    returning s.id into saved_id;
    if not found then raise exception 'loading_scheme_not_found'; end if;

    delete from public.loading_scheme_cars where scheme_id = saved_id;
  end if;

  if jsonb_array_length(p_cars) > 0 then
    insert into public.loading_scheme_cars (scheme_id, car_make, car_model, car_count, sort_order)
    select saved_id, c.car_make, c.car_model, c.car_count, c.sort_order
    from jsonb_populate_recordset(null::public.loading_scheme_cars, p_cars) c;
  end if;
  if jsonb_array_length(p_photos) > 0 then
    insert into public.loading_scheme_photos (
      scheme_id, category, file_path, file_name, mime_type, size_bytes, uploaded_by, is_required
    )
    select saved_id, p.category, p.file_path, p.file_name, p.mime_type, p.size_bytes, auth.uid(), p.is_required
    from jsonb_populate_recordset(null::public.loading_scheme_photos, p_photos) p;
  end if;
end;
$$;

revoke all on function public.submit_defect_report(jsonb, jsonb),
  public.submit_truck_acceptance_report(jsonb, jsonb), public.submit_loading_scheme(text, jsonb, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.submit_defect_report(jsonb, jsonb),
  public.submit_truck_acceptance_report(jsonb, jsonb), public.submit_loading_scheme(text, jsonb, jsonb, jsonb)
  to authenticated;

notify pgrst, 'reload schema';
commit;
