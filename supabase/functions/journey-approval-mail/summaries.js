import { summarizeAccountingPayroll } from '../../../pages/js/keliones-accounting.js';
import { reportResults } from '../../../pages/js/keliones-pdf.js';

const date = new Intl.DateTimeFormat('lt-LT', { dateStyle: 'short', timeZone: 'Europe/Vilnius' });
const quantity = new Intl.NumberFormat('lt-LT', { maximumFractionDigits: 3 });
const euro = new Intl.NumberFormat('lt-LT', { style: 'currency', currency: 'EUR', currencyDisplay: 'code' });
const metric = (value, unit = '') => value == null ? '—' : quantity.format(value) + (unit ? ' ' + unit : '');
const money = value => value == null ? 'Neskaičiuojama šiame pakete' : euro.format(value);

export function reportReviewSummary(details, fuelNorm = null) {
  const { journey } = details;
  const { consumed, actualRate, boardRate, eco } = reportResults(details);
  return [
    'Vairuotojas: ' + journey.driver_name,
    'Vilkikas: ' + journey.truck_number,
    'Reiso laikotarpis: ' + date.format(new Date(journey.started_at)) + ' – ' + date.format(new Date(journey.ended_at)),
    'Kuro likutis pradžioje: ' + metric(journey.start_fuel, 'l'),
    'Kuro likutis pabaigoje: ' + metric(journey.end_fuel, 'l'),
    'Sunaudota kuro: ' + metric(consumed, 'l'),
    'Faktinės kuro sąnaudos: ' + metric(actualRate, 'l/100 km'),
    'Kuro sąnaudos pagal borto kompiuterį: ' + metric(boardRate, 'l/100 km'),
    'Kuro norma: ' + (fuelNorm == null ? 'Nenustatyta' : metric(fuelNorm, 'l/100 km')),
    'Ekobalas: ' + metric(eco),
  ].join('\n');
}

export function accountingMailSummary(reports, sentOn = Date.now()) {
  const { bonuses, fines, salary } = summarizeAccountingPayroll(reports);
  const starts = reports.map(row => Date.parse(row.journey.started_at)).filter(Number.isFinite);
  const ends = reports.map(row => Date.parse(row.journey.ended_at)).filter(Number.isFinite);
  const drivers = new Set(reports.flatMap(({ journey, secondary_driver }) =>
    [journey.driver_name, secondary_driver ?? journey.co_driver_name]
      .map(name => name?.trim().replace(/_[0-9]{4}$/, '').replace(/\s+/g, ' ').toLowerCase()).filter(Boolean)));
  return [
    'Data: ' + date.format(sentOn),
    starts.length && ends.length
      ? 'Reisų laikotarpis: ' + date.format(Math.min(...starts)) + ' – ' + date.format(Math.max(...ends)) : '',
    'Vairuotojų skaičius: ' + drivers.size,
    'Bendra priedų suma prieš baudų išskaitas: ' + money(bonuses),
    'Bendra baudų suma pagal patvirtintas išskaitas: ' + money(fines),
    'Bendra atlyginimų suma su priedais po išskaitų: ' + money(salary),
  ].filter(Boolean).join('\n');
}
