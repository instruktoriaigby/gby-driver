begin;

create table public.journey_fuel_calibration (
  brand text not null,
  level_cm numeric(6,3) not null,
  left_liters numeric(8,2) not null,
  right_liters numeric(8,2) not null,
  primary key (brand, level_cm)
);
alter table public.journey_fuel_calibration enable row level security;
revoke all on public.journey_fuel_calibration from public, anon, authenticated;

-- Calibration rows are transcribed from the supplied XLSX files. The Mercedes
-- right-hand values come from the already scaled 390 L column.
insert into public.journey_fuel_calibration (brand, level_cm, left_liters, right_liters) values
  ('man', 0, 0, 0),
  ('man', 0.5, 3.89, 3.89),
  ('man', 1, 7.79, 7.79),
  ('man', 1.5, 11.74, 11.74),
  ('man', 2, 15.75, 15.75),
  ('man', 2.5, 19.83, 19.83),
  ('man', 3, 24, 24),
  ('man', 3.5, 28.17, 28.17),
  ('man', 4, 32.34, 32.34),
  ('man', 4.5, 36.51, 36.51),
  ('man', 5, 40.68, 40.68),
  ('man', 5.5, 44.85, 44.85),
  ('man', 6, 49.02, 49.02),
  ('man', 6.5, 53.19, 53.19),
  ('man', 7, 57.36, 57.36),
  ('man', 7.5, 61.53, 61.53),
  ('man', 8, 65.7, 65.7),
  ('man', 8.5, 69.87, 69.87),
  ('man', 9, 74.04, 74.04),
  ('man', 9.5, 78.21, 78.21),
  ('man', 10, 82.38, 82.38),
  ('man', 10.5, 86.55, 86.55),
  ('man', 11, 90.72, 90.72),
  ('man', 11.5, 94.89, 94.89),
  ('man', 12, 99.06, 99.06),
  ('man', 12.5, 103.23, 103.23),
  ('man', 13, 107.4, 107.4),
  ('man', 13.5, 111.57, 111.57),
  ('man', 14, 115.74, 115.74),
  ('man', 14.5, 119.91, 119.91),
  ('man', 15, 124.08, 124.08),
  ('man', 15.5, 128.25, 128.25),
  ('man', 16, 132.42, 132.42),
  ('man', 16.5, 136.59, 136.59),
  ('man', 17, 140.77, 140.77),
  ('man', 17.5, 144.96, 144.96),
  ('man', 18, 149.21, 149.21),
  ('man', 18.5, 153.5, 153.5),
  ('man', 19, 157.8, 157.8),
  ('man', 19.5, 161.1, 161.1),
  ('man', 20, 166.5, 166.5),
  ('man', 20.5, 170.8, 170.8),
  ('man', 21, 175.11, 175.11),
  ('man', 21.5, 179.42, 179.42),
  ('man', 22, 183.73, 183.73),
  ('man', 22.5, 188.04, 188.04),
  ('man', 23, 192.25, 192.25),
  ('man', 23.5, 196.46, 196.46),
  ('man', 24, 200.67, 200.67),
  ('man', 24.5, 204.88, 204.88),
  ('man', 25, 209.1, 209.1),
  ('man', 25.5, 213.31, 213.31),
  ('man', 26, 217.48, 217.48),
  ('man', 26.5, 221.69, 221.69),
  ('man', 27, 225.9, 225.9),
  ('man', 27.5, 230.11, 230.11),
  ('man', 28, 234.33, 234.33),
  ('man', 28.5, 238.55, 238.55),
  ('man', 29, 242.72, 242.72),
  ('man', 29.5, 246.89, 246.89),
  ('man', 30, 251.06, 251.06),
  ('man', 30.5, 255.23, 255.23),
  ('man', 31, 259.53, 259.53),
  ('man', 31.5, 263.93, 263.93),
  ('man', 32, 268.15, 268.15),
  ('man', 32.5, 272.65, 272.65),
  ('man', 33, 277.15, 277.15),
  ('man', 33.5, 281.55, 281.55),
  ('man', 34, 286.05, 286.05),
  ('man', 34.5, 290.55, 290.55),
  ('man', 35, 295.05, 295.05),
  ('man', 35.5, 299.49, 299.49),
  ('man', 36, 303.93, 303.93),
  ('man', 36.5, 308.37, 308.37),
  ('man', 37, 312.69, 312.69),
  ('man', 37.5, 317.04, 317.04),
  ('man', 38, 321.26, 321.26),
  ('man', 38.5, 325.48, 325.48),
  ('man', 39, 329.68, 329.68),
  ('man', 39.5, 333.85, 333.85),
  ('man', 40, 338.04, 338.04),
  ('man', 40.5, 342.26, 342.26),
  ('man', 41, 346.76, 346.76),
  ('man', 41.5, 351.31, 351.31),
  ('man', 42, 355.91, 355.91),
  ('man', 42.5, 360.51, 360.51),
  ('man', 43, 365.11, 365.11),
  ('man', 43.5, 369.71, 369.71),
  ('man', 44, 374.31, 374.31),
  ('man', 44.5, 378.81, 378.81),
  ('man', 45, 383.25, 383.25),
  ('man', 45.5, 387.85, 387.85),
  ('man', 46, 392.45, 392.45),
  ('man', 46.5, 396.95, 396.95),
  ('man', 47, 401.35, 401.35),
  ('man', 47.5, 405.79, 405.79),
  ('man', 48, 410.01, 410.01),
  ('man', 48.5, 414.2, 414.2),
  ('man', 49, 418.53, 418.53),
  ('man', 49.5, 423.03, 423.03),
  ('man', 50, 427.53, 427.53),
  ('man', 50.5, 432.08, 432.08),
  ('man', 51, 436.63, 436.63),
  ('man', 51.5, 441.13, 441.13),
  ('man', 52, 445.71, 445.71),
  ('man', 52.5, 450.2, 450.2),
  ('man', 53, 455.16, 455.16),
  ('man', 53.5, 459.06, 459.06),
  ('man', 54, 463.92, 463.92),
  ('man', 54.5, 468.1, 468.1),
  ('man', 55, 473.12, 473.12),
  ('man', 55.5, 477.17, 477.17),
  ('man', 56, 481.34, 481.34),
  ('man', 56.5, 485.94, 485.94),
  ('man', 57, 490.11, 490.11),
  ('man', 57.5, 494.28, 494.28),
  ('man', 58, 495.88, 495.88),
  ('man', 58.5, 500.05, 500.05),
  ('man', 59, 504.22, 504.22),
  ('man', 59.5, 508.88, 508.88),
  ('man', 60, 513.54, 513.54),
  ('man', 60.5, 517.94, 517.94),
  ('man', 61, 522.11, 522.11),
  ('man', 61.5, 526.28, 526.28),
  ('man', 62, 530.45, 530.45),
  ('man', 62.5, 534.61, 534.61),
  ('man', 63, 538.82, 538.82),
  ('man', 63.5, 543.02, 543.02),
  ('man', 64, 547.19, 547.19),
  ('man', 64.5, 551.36, 551.36),
  ('man', 65, 555.53, 555.53),
  ('man', 65.5, 559.7, 559.7),
  ('man', 66, 563.82, 563.82),
  ('man', 66.5, 567.99, 567.99),
  ('man', 67, 572.02, 572.02),
  ('man', 67.5, 576.08, 576.08),
  ('man', 68, 580, 580),
  ('mercedes_benz', 0, 0, 0),
  ('mercedes_benz', 0.5, 4.8, 3.63),
  ('mercedes_benz', 1, 9.6, 7.26),
  ('mercedes_benz', 1.5, 14.9, 9.07),
  ('mercedes_benz', 2, 20.2, 10.88),
  ('mercedes_benz', 2.5, 25.5, 12.7),
  ('mercedes_benz', 3, 30.8, 14.51),
  ('mercedes_benz', 3.5, 35.6, 16.78),
  ('mercedes_benz', 4, 40.5, 19.05),
  ('mercedes_benz', 4.5, 46.2, 21.31),
  ('mercedes_benz', 5, 52, 23.58),
  ('mercedes_benz', 5.5, 56.8, 26.3),
  ('mercedes_benz', 6, 61.7, 29.02),
  ('mercedes_benz', 6.5, 67, 32.2),
  ('mercedes_benz', 7, 72.3, 35.37),
  ('mercedes_benz', 7.5, 80, 37.64),
  ('mercedes_benz', 8, 87.7, 39.91),
  ('mercedes_benz', 8.5, 92.5, 42.63),
  ('mercedes_benz', 9, 97.3, 45.35),
  ('mercedes_benz', 9.5, 104, 48.52),
  ('mercedes_benz', 10, 110.8, 51.7),
  ('mercedes_benz', 10.5, 116.6, 55.33),
  ('mercedes_benz', 11, 122.4, 58.95),
  ('mercedes_benz', 11.5, 129.1, 61.67),
  ('mercedes_benz', 12, 135.8, 64.4),
  ('mercedes_benz', 12.5, 142.1, 67.12),
  ('mercedes_benz', 13, 148.4, 69.84),
  ('mercedes_benz', 13.5, 153.7, 73.01),
  ('mercedes_benz', 14, 159, 76.19),
  ('mercedes_benz', 14.5, 165.2, 79.36),
  ('mercedes_benz', 15, 171.5, 82.53),
  ('mercedes_benz', 15.5, 177.8, 85.26),
  ('mercedes_benz', 16, 184, 87.98),
  ('mercedes_benz', 16.5, 190.3, 91.15),
  ('mercedes_benz', 17, 196.5, 94.33),
  ('mercedes_benz', 17.5, 202.3, 97.05),
  ('mercedes_benz', 18, 208.1, 99.77),
  ('mercedes_benz', 18.5, 215.3, 102.94),
  ('mercedes_benz', 19, 222.5, 106.12),
  ('mercedes_benz', 19.5, 228.8, 109.29),
  ('mercedes_benz', 20, 235.1, 112.47),
  ('mercedes_benz', 20.5, 241.3, 115.19),
  ('mercedes_benz', 21, 247.6, 117.91),
  ('mercedes_benz', 21.5, 253.9, 120.63),
  ('mercedes_benz', 22, 260.1, 123.35),
  ('mercedes_benz', 22.5, 266.4, 126.98),
  ('mercedes_benz', 23, 272.6, 130.6),
  ('mercedes_benz', 23.5, 278.9, 133.78),
  ('mercedes_benz', 24, 285.5, 136.95),
  ('mercedes_benz', 24.5, 291, 140.58),
  ('mercedes_benz', 25, 296.7, 144.21),
  ('mercedes_benz', 25.5, 303.5, 147.84),
  ('mercedes_benz', 26, 310.2, 151.47),
  ('mercedes_benz', 26.5, 315.5, 154.64),
  ('mercedes_benz', 27, 320.8, 157.81),
  ('mercedes_benz', 27.5, 327.1, 160.53),
  ('mercedes_benz', 28, 333.3, 163.26),
  ('mercedes_benz', 28.5, 336.7, 165.52),
  ('mercedes_benz', 29, 340.1, 167.79),
  ('mercedes_benz', 29.5, 346.3, 171.42),
  ('mercedes_benz', 30, 352.6, 175.05),
  ('mercedes_benz', 30.5, 358.9, 178.22),
  ('mercedes_benz', 31, 365.1, 181.4),
  ('mercedes_benz', 31.5, 371.4, 184.57),
  ('mercedes_benz', 32, 377.7, 187.74),
  ('mercedes_benz', 32.5, 383.4, 190.47),
  ('mercedes_benz', 33, 389.2, 193.19),
  ('mercedes_benz', 33.5, 395.5, 196.81),
  ('mercedes_benz', 34, 401.7, 200.44),
  ('mercedes_benz', 34.5, 407.5, 204.07),
  ('mercedes_benz', 35, 413.3, 207.7),
  ('mercedes_benz', 35.5, 419.1, 211.33),
  ('mercedes_benz', 36, 424.9, 214.95),
  ('mercedes_benz', 36.5, 431.6, 217.67),
  ('mercedes_benz', 37, 438.4, 220.4),
  ('mercedes_benz', 37.5, 444.6, 223.57),
  ('mercedes_benz', 38, 450.9, 226.74),
  ('mercedes_benz', 38.5, 457.1, 229.47),
  ('mercedes_benz', 39, 463.4, 232.19),
  ('mercedes_benz', 39.5, 470.1, 235.36),
  ('mercedes_benz', 40, 476.9, 238.53),
  ('mercedes_benz', 40.5, 483.2, 241.71),
  ('mercedes_benz', 41, 489.4, 244.88),
  ('mercedes_benz', 41.5, 497.6, 247.6),
  ('mercedes_benz', 42, 505.8, 250.33),
  ('mercedes_benz', 42.5, 511.1, 253.95),
  ('mercedes_benz', 43, 516.4, 257.58),
  ('mercedes_benz', 43.5, 523.1, 261.21),
  ('mercedes_benz', 44, 529.9, 264.84),
  ('mercedes_benz', 44.5, 535.7, 268.47),
  ('mercedes_benz', 45, 541.4, 272.09),
  ('mercedes_benz', 45.5, 548.7, 274.81),
  ('mercedes_benz', 46, 555.9, 277.53),
  ('mercedes_benz', 46.5, 561.2, 280.71),
  ('mercedes_benz', 47, 566.5, 283.88),
  ('mercedes_benz', 47.5, 572.8, 287.06),
  ('mercedes_benz', 48, 579, 290.23),
  ('mercedes_benz', 48.5, 585.3, 292.5),
  ('mercedes_benz', 49, 591.5, 294.77),
  ('mercedes_benz', 49.5, 598.3, 297.49),
  ('mercedes_benz', 50, 605, 300.21),
  ('mercedes_benz', 50.5, 611.3, 303.84),
  ('mercedes_benz', 51, 617.5, 307.47),
  ('mercedes_benz', 51.5, 623.8, 311.09),
  ('mercedes_benz', 52, 630.1, 314.72),
  ('mercedes_benz', 52.5, 636.3, 317.44),
  ('mercedes_benz', 53, 642.6, 320.16),
  ('mercedes_benz', 53.5, 648.9, 323.79),
  ('mercedes_benz', 54, 655.1, 327.42),
  ('mercedes_benz', 54.5, 661.9, 330.14),
  ('mercedes_benz', 55, 668.6, 332.86),
  ('mercedes_benz', 55.5, 675.4, 335.58),
  ('mercedes_benz', 56, 682.1, 338.3),
  ('mercedes_benz', 56.5, 687.4, 341.48),
  ('mercedes_benz', 57, 692.7, 344.65),
  ('mercedes_benz', 57.5, 699, 347.83),
  ('mercedes_benz', 58, 705.2, 351),
  ('mercedes_benz', 58.5, 711.5, 353.72),
  ('mercedes_benz', 59, 717.7, 356.44),
  ('mercedes_benz', 59.5, 724, 359.62),
  ('mercedes_benz', 60, 730.3, 362.79),
  ('mercedes_benz', 60.5, 736, 365.51),
  ('mercedes_benz', 61, 741.8, 368.23),
  ('mercedes_benz', 61.5, 747.6, 370.95),
  ('mercedes_benz', 62, 753.4, 373.67),
  ('mercedes_benz', 62.5, 760.1, 376.4),
  ('mercedes_benz', 63, 766.9, 379.12),
  ('mercedes_benz', 63.5, 772.7, 381.84),
  ('mercedes_benz', 64, 778.4, 384.56),
  ('mercedes_benz', 64.5, 784.2, 387.28),
  ('mercedes_benz', 65, 790, 390);

alter table public.journey_sheets
  add column transport_mode text,
  add column truck_brand text,
  add column start_left_reading numeric(10,3),
  add column start_right_reading numeric(10,3),
  add column start_left_liters numeric(10,3),
  add column start_right_liters numeric(10,3),
  add column end_left_reading numeric(10,3),
  add column end_right_reading numeric(10,3),
  add column end_left_liters numeric(10,3),
  add column end_right_liters numeric(10,3),
  add constraint journey_sheets_fleet_brand check (
    (transport_mode is null and truck_brand is null)
    or (transport_mode is not null and truck_brand is not null and (
      (transport_mode = 'truck' and truck_brand in ('mercedes_benz', 'man'))
      or (transport_mode = 'car_transporter' and truck_brand in ('mercedes_benz', 'scania', 'volvo', 'renault'))
    ))
  ),
  add constraint journey_sheets_start_tanks check (
    num_nonnulls(start_left_reading, start_right_reading, start_left_liters, start_right_liters) = 0
    or (num_nonnulls(start_left_reading, start_right_reading, start_left_liters, start_right_liters) = 4
      and truck_brand is not null and start_fuel = start_left_liters + start_right_liters)
  ),
  add constraint journey_sheets_end_tanks check (
    (num_nonnulls(end_left_reading, end_right_reading, end_left_liters, end_right_liters) = 0
      and (ended_at is null or start_left_reading is null))
    or (num_nonnulls(end_left_reading, end_right_reading, end_left_liters, end_right_liters) = 4
      and ended_at is not null and truck_brand is not null and end_fuel = end_left_liters + end_right_liters)
  );

create function public.journey_tank_liters(p_mode text, p_brand text, p_side text, p_reading numeric)
returns numeric language plpgsql stable set search_path = ''
as $$
declare
  low_point public.journey_fuel_calibration;
  high_point public.journey_fuel_calibration;
  low_liters numeric;
  high_liters numeric;
begin
  if p_reading is null or not (p_reading between 0 and 4999999.999) or p_reading <> round(p_reading, 3) then
    raise exception 'journey_invalid_fuel';
  end if;
  if p_mode = 'car_transporter' then return p_reading; end if;
  select * into low_point from public.journey_fuel_calibration
  where brand = p_brand and level_cm <= p_reading order by level_cm desc limit 1;
  select * into high_point from public.journey_fuel_calibration
  where brand = p_brand and level_cm >= p_reading order by level_cm limit 1;
  if low_point.level_cm is null or high_point.level_cm is null then
    raise exception 'journey_invalid_fuel';
  end if;
  low_liters := case when p_side = 'left' then low_point.left_liters else low_point.right_liters end;
  high_liters := case when p_side = 'left' then high_point.left_liters else high_point.right_liters end;
  if low_point.level_cm = high_point.level_cm then return low_liters; end if;
  return round(low_liters + (high_liters - low_liters)
    * (p_reading - low_point.level_cm) / (high_point.level_cm - low_point.level_cm), 2);
end;
$$;

create function public.journey_check_fleet(p_mode text, p_brand text)
returns void language plpgsql stable set search_path = ''
as $$
declare
  v_role text;
begin
  select role::text into v_role from public.profiles where id = auth.uid();
  if public.journey_driver_name() is null then
    raise exception 'journey_forbidden' using errcode = '42501';
  end if;
  if p_mode is null or p_brand is null or not (
    (p_mode = 'truck' and p_brand in ('mercedes_benz', 'man')
      and v_role in ('admin', 'truck_driver', 'truck_master_driver'))
    or (p_mode = 'car_transporter' and p_brand in ('mercedes_benz', 'scania', 'volvo', 'renault')
      and v_role in ('admin', 'driver', 'master_driver'))
  ) then
    raise exception 'journey_invalid_fleet';
  end if;
end;
$$;

create function public.journey_read_handover_v2(p_truck text)
returns table (
  previous_journey_id uuid, start_odometer integer,
  transport_mode text, truck_brand text, start_left_reading numeric, start_right_reading numeric
)
language sql stable security definer set search_path = ''
as $$
  select h.previous_journey_id, h.start_odometer, j.transport_mode, j.truck_brand,
    j.end_left_reading, j.end_right_reading
  from public.journey_read_handover(p_truck) h
  join public.journey_sheets j on j.id = h.previous_journey_id
$$;

create function public.journey_start_v2(
  p_id uuid, p_truck text, p_co_driver text, p_previous_id uuid, p_odometer integer,
  p_mode text, p_brand text, p_left numeric, p_right numeric
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  v_previous public.journey_sheets;
  v_journey public.journey_sheets;
  v_left numeric;
  v_right numeric;
begin
  perform public.journey_check_fleet(p_mode, p_brand);
  -- The original write handles authorization, retries and serializes starts for the truck.
  -- The aggregate is filled below in the same transaction as the per-tank readings.
  v_journey := public.journey_start(p_id, p_truck, p_co_driver, p_previous_id, p_odometer, 0);
  if v_journey.truck_brand is not null then return v_journey; end if;
  select * into v_previous from public.journey_sheets where id = v_journey.previous_journey_id;
  if v_previous.transport_mode = p_mode and v_previous.truck_brand = p_brand
    and v_previous.end_left_reading is not null and v_previous.end_right_reading is not null then
    p_left := v_previous.end_left_reading;
    p_right := v_previous.end_right_reading;
    v_left := v_previous.end_left_liters;
    v_right := v_previous.end_right_liters;
  else
    v_left := public.journey_tank_liters(p_mode, p_brand, 'left', p_left);
    v_right := public.journey_tank_liters(p_mode, p_brand, 'right', p_right);
  end if;
  update public.journey_sheets
    set transport_mode = p_mode, truck_brand = p_brand,
      start_left_reading = p_left, start_right_reading = p_right,
      start_left_liters = v_left, start_right_liters = v_right, start_fuel = v_left + v_right
    where id = v_journey.id returning * into v_journey;
  return v_journey;
end;
$$;

create function public.journey_finish_v2(
  p_id uuid, p_odometer integer, p_mode text, p_brand text, p_left numeric, p_right numeric
)
returns public.journey_sheets language plpgsql security definer set search_path = ''
as $$
declare
  v_journey public.journey_sheets;
  v_left numeric;
  v_right numeric;
begin
  perform public.journey_check_fleet(p_mode, p_brand);
  select * into v_journey from public.journey_sheets
    where id = p_id and driver_id = auth.uid() for update;
  if not found then raise exception 'journey_forbidden' using errcode = '42501'; end if;
  if v_journey.ended_at is not null then return v_journey; end if;
  if v_journey.truck_brand is not null
    and (v_journey.transport_mode <> p_mode or v_journey.truck_brand <> p_brand) then
    raise exception 'journey_invalid_fleet';
  end if;
  v_left := public.journey_tank_liters(p_mode, p_brand, 'left', p_left);
  v_right := public.journey_tank_liters(p_mode, p_brand, 'right', p_right);
  update public.journey_sheets
    set transport_mode = p_mode, truck_brand = p_brand, end_odometer = p_odometer,
      end_left_reading = p_left, end_right_reading = p_right, end_left_liters = v_left, end_right_liters = v_right,
      end_fuel = v_left + v_right, ended_at = clock_timestamp()
    where id = p_id returning * into v_journey;
  return v_journey;
end;
$$;

revoke all on function public.journey_tank_liters(text, text, text, numeric) from public, anon, authenticated;
revoke all on function public.journey_check_fleet(text, text) from public, anon, authenticated;
revoke all on function public.journey_read_handover_v2(text) from public, anon, authenticated;
revoke all on function public.journey_start_v2(uuid, text, text, uuid, integer, text, text, numeric, numeric) from public, anon, authenticated;
revoke all on function public.journey_finish_v2(uuid, integer, text, text, numeric, numeric) from public, anon, authenticated;
grant execute on function public.journey_read_handover_v2(text) to authenticated;
grant execute on function public.journey_start_v2(uuid, text, text, uuid, integer, text, text, numeric, numeric) to authenticated;
grant execute on function public.journey_finish_v2(uuid, integer, text, text, numeric, numeric) to authenticated;

notify pgrst, 'reload schema';
commit;
