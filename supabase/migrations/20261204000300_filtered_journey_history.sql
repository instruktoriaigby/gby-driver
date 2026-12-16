begin;

create or replace function public.journey_history_search_text(p_text text)
returns text language sql immutable strict security invoker set search_path = ''
as $$
  select regexp_replace(normalize(lower(p_text), NFD), U&'[\0300-\036f]', '', 'g')
$$;

create or replace function public.journey_history_column_matches(
  j public.journey_sheets, p_column text, p_term text, p_format jsonb
)
returns boolean language plpgsql stable security invoker set search_path = ''
as $$
declare
  label text;
  metric numeric;
  progress jsonb := case when j.ended_at is null then j.report_progress end;
  distance numeric;
  purchased numeric;
  consumed numeric;
  actual_rate numeric;
  board_rate numeric;
begin
  case p_column
    when 'truck' then label := j.truck_number;
    when 'driver' then label := j.driver_name;
    when 'coDriver' then label := j.co_driver_name;
    when 'list.status' then label := p_format->'approval'->>case
      when j.ended_at is null then 'active'
      when j.report_approved_at is null then 'unapproved' else 'approved' end;
    when 'fleet' then label := p_format->'fleet'->>coalesce(j.transport_mode, 'null');
    when 'brand' then label := coalesce(p_format->'brand'->>j.truck_brand, j.truck_brand);
    when 'startedAt' then label := to_char(j.started_at at time zone 'Europe/Vilnius', 'YYYY-MM-DD HH24:MI:SS');
    when 'endedAt' then label := to_char(j.ended_at at time zone 'Europe/Vilnius', 'YYYY-MM-DD HH24:MI:SS');
    when 'summaryFields.workDays' then metric := greatest(0,
      (coalesce(j.ended_at, statement_timestamp()) at time zone 'Europe/Vilnius')::date
      - (j.started_at at time zone 'Europe/Vilnius')::date + 1);
    when 'summaryFields.distance' then metric := coalesce(j.end_odometer,
      (j.report_progress->>'odometer')::numeric) - j.start_odometer;
    when 'startOdometer' then metric := j.start_odometer;
    when 'endOdometer' then metric := j.end_odometer;
    when 'reports.progressOdometer' then metric := (j.report_progress->>'odometer')::numeric;
    when 'reports.lastProgress' then label := to_char(
      (j.report_progress->>'measured_at')::timestamptz at time zone 'Europe/Vilnius', 'YYYY-MM-DD HH24:MI:SS');
    when 'startFuel' then metric := j.start_fuel;
    when 'endFuel' then metric := j.end_fuel;
    when 'fuelPurchased' then metric := coalesce(j.fuel_purchased_override, public.journey_fuel_purchased(j));
    when 'reports.board' then metric := coalesce(j.report_board_l100, (j.report_progress->>'board_l100')::numeric);
    when 'reports.eco' then metric := coalesce(j.report_eco_score, (j.report_progress->>'eco_score')::numeric);
    when 'startDates.basis' then label := p_format->'startBasis'->>j.start_basis;
    when 'startDates.date' then label := to_char(j.start_requested_date, 'YYYY-MM-DD');
    when 'startDates.reviewStatus' then label := p_format->'startStatus'->>j.start_date_status;
    when 'summaryFields.fuelThefts' then metric := j.fuel_theft_count;
    when 'summaryFields.fuelStolenLiters' then metric := j.fuel_stolen_liters;
    when 'summaryFields.trafficAccidents' then metric := j.traffic_accident_count;
    when 'summaryFields.cargoDefects' then metric := j.cargo_defect_count;
    when 'accounting.eco' then
      if j.ended_at is not null then
        metric := (public.journey_bonus_summary(j)->>'eco_daily')::numeric;
        if metric is null and j.report_eco_score between 0 and 100
          and j.transport_mode in ('truck', 'car_transporter') then
          metric := case
            when j.report_eco_score < 60 then -3
            when j.report_eco_score >= 95 then case when j.transport_mode = 'truck' then 4 else 5 end
            when j.transport_mode = 'car_transporter' and j.report_eco_score >= 90 then
              case when j.truck_brand = 'mercedes_benz' then 5 else 4 end
            when j.transport_mode = 'car_transporter' and j.report_eco_score >= 85
              and j.truck_brand = 'mercedes_benz' then 4
            when (j.transport_mode = 'truck' and j.report_eco_score >= 83)
              or (j.transport_mode = 'car_transporter' and j.report_eco_score >= 85) then 3
            when j.report_eco_score >= 76 then 2
            when j.report_eco_score >= 66 then 1
            else 0 end;
        end if;
      end if;
    else
      if p_column not in ('review.consumed', 'reports.actualRate', 'reports.rateDifference') then
        return false;
      end if;
      purchased := coalesce(j.fuel_purchased_override, public.journey_fuel_purchased(j));
      consumed := floor((j.start_fuel + purchased
        - case when j.ended_at is null then (progress->>'fuel')::numeric else j.end_fuel end
        + case when j.fuel_theft_count > 0 then coalesce(j.fuel_stolen_liters, 0) else 0 end
        ) * 1000 + 0.5) / 1000;
      distance := case when j.ended_at is null then (progress->>'odometer')::numeric
        else j.end_odometer end - j.start_odometer;
      actual_rate := case when distance > 0 then consumed * 100 / distance end;
      board_rate := case when j.ended_at is null then (progress->>'board_l100')::numeric
        else j.report_board_l100 end;
      metric := case p_column when 'review.consumed' then consumed
        when 'reports.actualRate' then actual_rate else board_rate - actual_rate end;
  end case;

  if metric is not null then
    return strpos(trim_scale(metric)::text, p_term) > 0
      or strpos(translate(rtrim(rtrim(to_char(metric, 'FM999,999,999,999,990.000'), '0'), '.'),
        '.,', coalesce(p_format->>'decimal', '.') || coalesce(p_format->>'group', ',')), p_term) > 0;
  end if;
  return coalesce(strpos(public.journey_history_search_text(label), p_term) > 0, false);
end;
$$;

create or replace function public.journey_history_page(
  p_filters jsonb, p_format jsonb, p_limit integer default 26,
  p_before_at timestamptz default null, p_before_id uuid default null,
  p_ids uuid[] default null, p_closed_only boolean default false
)
returns setof public.journey_sheets
language sql stable security invoker set search_path = ''
as $$
  select j.*
  from public.journey_sheets j
  where (p_before_at is null or (j.started_at, j.id) < (p_before_at, p_before_id))
    and (p_ids is null or j.id = any(p_ids))
    and (not p_closed_only or j.ended_at is not null)
    and (p_filters->>'status' is distinct from 'active' or j.ended_at is null)
    and (p_filters->>'status' is distinct from 'closed' or j.ended_at is not null)
    and (p_filters->>'approval' is distinct from 'approved' or j.report_approved_at is not null)
    and (p_filters->>'approval' is distinct from 'unapproved'
      or (j.ended_at is not null and j.report_approved_at is null))
    and (p_filters->>'from' is null or j.ended_at >=
      ((p_filters->>'from')::date::timestamp at time zone 'Europe/Vilnius'))
    and (p_filters->>'to' is null or j.ended_at <
      (((p_filters->>'to')::date + 1)::timestamp at time zone 'Europe/Vilnius'))
    and (coalesce(p_filters->>'search', '') = ''
      or (coalesce(p_filters->>'truck', '') <> '' and strpos(j.truck_number, p_filters->>'truck') > 0)
      or strpos(public.journey_history_search_text(j.driver_name), p_filters->>'search') > 0
      or strpos(public.journey_history_search_text(j.co_driver_name), p_filters->>'search') > 0)
    and not exists (
      select 1 from jsonb_each_text(coalesce(p_filters->'columns', '{}'::jsonb)) as f(column_name, term)
      where not public.journey_history_column_matches(j, f.column_name, f.term, p_format)
    )
  order by j.started_at desc, j.id desc
  limit least(greatest(coalesce(p_limit, 26), 1), 200)
$$;

revoke all on function public.journey_history_search_text(text),
  public.journey_history_column_matches(public.journey_sheets, text, text, jsonb),
  public.journey_history_page(jsonb, jsonb, integer, timestamptz, uuid, uuid[], boolean)
  from public, anon, authenticated;
grant execute on function public.journey_history_search_text(text),
  public.journey_history_column_matches(public.journey_sheets, text, text, jsonb),
  public.journey_history_page(jsonb, jsonb, integer, timestamptz, uuid, uuid[], boolean)
  to authenticated;

notify pgrst, 'reload schema';
commit;
