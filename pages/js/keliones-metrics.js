const vilniusCalendar = new Intl.DateTimeFormat('en-CA', {
  timeZone: 'Europe/Vilnius', year: 'numeric', month: '2-digit', day: '2-digit'
});

export function vilniusCalendarDay(value) {
  const date = new Date(value);
  if (!Number.isFinite(date.getTime())) return NaN;
  const parts = Object.fromEntries(vilniusCalendar.formatToParts(date).map(({ type, value }) => [type, value]));
  return Date.UTC(Number(parts.year), Number(parts.month) - 1, Number(parts.day)) / 86400000;
}

export function journeyWorkDays(startedAt, endedAt = Date.now()) {
  const days = vilniusCalendarDay(endedAt) - vilniusCalendarDay(startedAt) + 1;
  return Number.isFinite(days) ? Math.max(0, days) : null;
}

const TRUCK_ECO_RATES = [[95, 4], [83, 3], [76, 2], [66, 1]];
const TRANSPORTER_ECO_RATES = [[95, 5], [90, 4, 5], [85, 3, 4], [76, 2], [66, 1]];

export function automaticEcoDailyRate(journey) {
  if (!journey.ended_at || journey.report_eco_score == null || journey.report_eco_score === '') return null;
  const score = Number(journey.report_eco_score);
  if (!Number.isFinite(score) || score < 0 || score > 100) return null;
  const rates = journey.transport_mode === 'truck' ? TRUCK_ECO_RATES
    : journey.transport_mode === 'car_transporter' ? TRANSPORTER_ECO_RATES : null;
  if (!rates) return null;
  if (score < 60) return journey.transport_mode === 'truck' ? -3 : 0;
  const tier = rates.find(([minimum]) => score >= minimum);
  if (!tier) return 0;
  const [, standard, mercedes = standard] = tier;
  return journey.truck_brand === 'mercedes_benz' ? mercedes : standard;
}

const cents = value => Math.round(Number(value ?? 0) * 100);

export function calculateJourneyBonuses(journey, bonuses = journey.journey_bonus_summary, workDays) {
  const days = journey.ended_at
    ? workDays ?? journeyWorkDays(journey.started_at, journey.ended_at) ?? 0
    : 0;
  const automaticDaily = automaticEcoDailyRate(journey);
  const daily = journey.ended_at ? automaticDaily === -3 ? -3 : bonuses?.eco_daily ?? automaticDaily : null;
  const kilometers = journey.start_odometer != null && journey.end_odometer != null
    ? journey.end_odometer - journey.start_odometer : 0;
  const automaticDistanceCents = days > 0 ? Math.max(0, Math.round((kilometers * 7 - days * 2750) * 10 / 7)) : 0;
  const distanceCents = days > 0 && bonuses?.distance_bonus != null
    ? cents(bonuses.distance_bonus) : automaticDistanceCents;
  const incentive = cents(bonuses?.incentive_bonus);
  const manager = cents(bonuses?.manager_bonus);
  const otherCents = bonuses?.other_bonus_total == null ? incentive + manager : cents(bonuses.other_bonus_total);
  const otherWithDistance = distanceCents + otherCents;
  const eco = cents(daily) * days;
  return {
    daily, eco: eco / 100, distance: distanceCents / 100, incentive: incentive / 100, manager: manager / 100,
    total: Math.max(0, otherWithDistance + eco) / 100
  };
}
