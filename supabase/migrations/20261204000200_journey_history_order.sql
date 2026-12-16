create index if not exists journey_sheets_history_order
  on public.journey_sheets (started_at desc, id desc);
