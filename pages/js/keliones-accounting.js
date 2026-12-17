import { calculateJourneyBonuses } from './keliones-metrics.js';
import { reportResults } from './keliones-pdf.js';

export const accountingColumns = [
  'Vairuotojas', 'Vilkikas', 'Pradžia', 'Pabaiga', 'Parkas', 'Darbo dienos', 'Kilometrai', 'Ekobalas',
  'Odometras pradžioje', 'Odometras pabaigoje', 'Kuro likutis pradžioje (l)', 'Kuro likutis pabaigoje (l)',
  'Įpilta kuro (l)', 'Iš viso sunaudota kuro (l)', 'AdBlue (l)', 'Borto sąnaudos (l/100 km)', 'Faktinės sąnaudos (l/100 km)',
  'Skirtumas (borto − faktinės, l/100 km)', 'Kuro vagystės', 'Pavogta kuro (l)', 'Eismo įvykiai', 'Krovinio defektai',
  'Pirkimai ir baudos', 'Kompensuojama', 'Vairuotojas dengia', 'Eko tarifas (EUR/d.)', 'Ekopriedas (EUR)',
  'Priedas už km (EUR)', 'Skatinamasis priedas (EUR)', 'Vadybininko priedas (EUR)', 'Priedų suma (EUR)',
  'Dienos atlyginimo tarifas (EUR/d.)', 'ADR priedas (EUR)', 'Baudų išskaita (EUR)', 'Dienos atlygis iš viso (EUR)',
  'Priedai po išskaitų (EUR)', 'Iš viso (EUR)', 'Sukčiavimo atvejo žyma'
];
export const payrollColumns = [31, 32, 33, 34, 35, 36];
const conductColumn = 37;
export const defaultAccountingColumns = [0, 1, 2, 3, 4, 5, 6, 7, 22, 23, 24, 25, 26, 27, 28, 29, 30, conductColumn];
const types = { fuel: 'Kuras', adblue: 'AdBlue', road: 'Kelio mokestis', bridge: 'Tiltas',
  tunnel: 'Tunelis', fine: 'Bauda', parking: 'Stovėjimas', wash: 'Plovimas', service: 'Servisas', other: 'Kita' };
const methods = { fuel_card: 'Įmonės kuro kortelė', ew_credit: 'EW kreditinė', personal: 'Asmeniniai pinigai' };
const country = new Intl.DisplayNames('lt', { type: 'region' });
const day = new Intl.DateTimeFormat('lt-LT', { timeZone: 'Europe/Vilnius', dateStyle: 'short' });
const decimal = new Intl.NumberFormat('lt-LT', { useGrouping: false, maximumFractionDigits: 3 });
const cents = value => Math.round(Number(value ?? 0) * 100);
const formatNumber = value => typeof value === 'number' ? decimal.format(value).replace('−', '-') : (value ?? '');

function reportPayrollAmounts(bonus, payroll, days) {
  const base = cents(payroll.daily_rate) * days;
  const gross = cents(bonus.distance) + cents(bonus.eco) + cents(bonus.incentive)
    + cents(bonus.manager) + cents(payroll.adr_bonus);
  const fines = cents(payroll.fine_deduction);
  const net = Math.max(0, gross - fines);
  return { base, gross: Math.max(0, gross), fines, net, total: base + net };
}

export function summarizeAccountingPayroll(rows) {
  let bonuses = 0;
  let fines = 0;
  let salary = 0;
  let hasPayroll = false;
  for (const row of rows) {
    const bonus = calculateJourneyBonuses(row.journey, row.bonuses, row.work_days);
    if (row.journey.transport_mode === 'truck' && row.payroll) {
      const amounts = reportPayrollAmounts(bonus, row.payroll, row.work_days);
      bonuses += amounts.gross;
      fines += amounts.fines;
      salary += amounts.total;
      hasPayroll = true;
    } else {
      bonuses += cents(bonus.total);
    }
  }
  return { bonuses: bonuses / 100, fines: hasPayroll ? fines / 100 : null, salary: hasPayroll ? salary / 100 : null };
}

function currencyTotals(expenses, share) {
  const totals = new Map();
  for (const expense of expenses) {
    const amount = share(expense);
    if (amount > 0 && expense.currency) totals.set(expense.currency, (totals.get(expense.currency) || 0) + amount);
  }
  return [...totals.entries()].sort().map(([currency, amount]) => decimal.format(amount / 100) + ' ' + currency).join(' · ');
}

export function accountingData(rows) {
  return [accountingColumns, ...rows.flatMap(({ journey, secondary_driver, work_days, bonuses, expenses = [], payroll }) => {
    const started = day.format(new Date(journey.started_at));
    const ended = day.format(new Date(journey.ended_at));
    const volume = type => expenses.filter(item => item.expense_type === type)
      .reduce((sum, item) => sum + Math.round(Number(item.quantity_liters ?? 0) * 1000), 0) / 1000;
    const { purchased, consumed, actualRate, rateDifference, distance } = reportResults({ journey, fuel_purchased: volume('fuel') });
    const bonus = calculateJourneyBonuses(journey, bonuses, work_days);
    const payrollAmounts = journey.transport_mode === 'truck' && payroll
      ? reportPayrollAmounts(bonus, payroll, work_days) : null;
    const pay = payrollAmounts ? [
      payroll.daily_rate, payroll.adr_bonus, payroll.fine_deduction,
      payrollAmounts.base / 100, payrollAmounts.net / 100, payrollAmounts.total / 100
    ] : Array(payrollColumns.length).fill(null);
    const purchases = expenses.map(item => [
      day.format(new Date(item.recorded_at)), item.recorded_by_name, types[item.expense_type],
      methods[item.payment_method], item.country && country.of(item.country),
      item.quantity_liters != null ? decimal.format(item.quantity_liters) + ' l' : '',
      item.amount != null ? decimal.format(item.amount) + ' ' + item.currency : '', item.description,
      item.approval_decision === 'compensate' ? 'Kompensuojama ' + decimal.format(item.compensated_amount ?? item.amount) + ' ' + item.currency
        : item.approval_decision === 'do_not_compensate' ? 'Nekompensuojama' : ''
    ].filter(Boolean).join(' · ')).join(' | ');
    const primary = [
      journey.driver_name, journey.truck_number, started, ended,
      journey.transport_mode === 'truck' ? 'Vilkikų parkas' : 'Autovežių parkas',
      work_days, distance, journey.report_eco_score,
      journey.start_odometer, journey.end_odometer, journey.start_fuel, journey.end_fuel, purchased, consumed, volume('adblue'),
      journey.report_board_l100, actualRate, rateDifference, journey.fuel_theft_count, journey.fuel_stolen_liters, journey.traffic_accident_count,
      journey.cargo_defect_count, purchases,
      currencyTotals(expenses, item => item.approval_decision === 'compensate' ? cents(item.compensated_amount ?? item.amount) : 0),
      currencyTotals(expenses, item => item.approval_decision ? cents(item.amount) - cents(item.compensated_amount) : 0),
      bonus.daily, bonus.eco, bonus.distance, bonus.incentive, bonus.manager, bonus.total, ...pay, journey.conduct_comment
    ];
    const secondary = [secondary_driver, journey.truck_number, started, ended, ...Array(accountingColumns.length - 4).fill('')];
    return secondary_driver ? [primary, secondary] : [primary];
  })];
}

function csvCell(value) {
  let text = String(formatNumber(value)).replace(/[\r\n\t]+/g, ' ');
  if (typeof value === 'string' && /^\s*[=+@-]/.test(text)) text = "'" + text;
  return '"' + text.replaceAll('"', '""') + '"';
}

export function accountingCsv(rows, selectedColumns) {
  const data = accountingData(rows);
  return tableCsv(data.map(row => (selectedColumns ?? defaultAccountingColumns).map(index => row[index])));
}

export function tableCsv(rows) {
  return '\uFEFF' + rows.map(row => row.map(csvCell).join(';')).join('\r\n');
}

export function downloadTableCsv(rows, filename) {
  downloadCsv(tableCsv(rows), filename);
}

function downloadCsv(csv, filename) {
  const url = URL.createObjectURL(new Blob([csv], { type: 'text/csv;charset=utf-8' }));
  const link = document.createElement('a');
  link.href = url;
  link.download = filename;
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

export function downloadAccountingCsv(rows, selectedColumns) {
  downloadCsv(accountingCsv(rows, selectedColumns), 'keliones-lapai-buhalterijai.csv');
}

const escapeHtml = value => String(formatNumber(value)).replaceAll('&', '&amp;')
  .replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

export function accountingPdfHtml(rows, selectedColumns, warningMarkup = () => '') {
  const [head, ...data] = accountingData(rows);
  const driverMarks = rows.flatMap(({ journey, secondary_driver }) => [
    warningMarkup(journey, journey.driver_name, journey.driver_id),
    ...(secondary_driver ? [warningMarkup(journey, secondary_driver)] : [])
  ]);
  const cellContent = (value, column, rowIndex) => escapeHtml(value) + (column === 0 ? driverMarks[rowIndex] : '');
  const defaultGroups = [
    ['Vairuotojas', 9, [0]], ['Vilkikas', 6, [1]], ['Reiso datos', 8, [2, 3]],
    ['Suvestinė', 10, [4, 5, 6, 7]], ['Rodmenys ir kuras', 16, [8, 9, 10, 11, 12, 13, 14, 15, 16, 17]],
    ['Įvykiai', 9, [18, 19, 20, 21]], ['Pirkimai ir baudos', 15, [22]], ['Kompensacijos', 9, [23, 24]],
    ['Priedai', 18, [25, 26, 27, 28, 29, 30]], ['Sukčiavimo atvejo žyma', 10, [conductColumn]]
  ];
  const selected = selectedColumns ? new Set(selectedColumns) : null;
  const groups = selected && selected.size <= 12
    ? defaultGroups.flatMap(([, width, indexes]) => indexes.filter(index => selected.has(index))
      .map(index => [head[index], width / indexes.length, [index]]))
    : defaultGroups.map(([label, width, indexes]) => [
      label, width, selected ? indexes.filter(index => selected.has(index)) : indexes
    ]).filter(([, , indexes]) => indexes.length);
  const totalWidth = groups.reduce((sum, [, width]) => sum + width, 0);
  return `<!doctype html><html lang="lt"><meta charset="utf-8"><title>Kelionės lapai buhalterijai</title>
    <style>
      @page { size: A3 landscape; margin: 9mm; }
      body { font: 8pt Arial,sans-serif; color: #182234; padding: 5mm; }
      h1 { font-size: 16pt; }
      table { border-collapse: collapse; width: 100%; table-layout: fixed; }
      th, td { padding: 1.3mm; border: 1px solid #c4cedb; text-align: left; vertical-align: top; overflow-wrap: anywhere; }
      th { background: #e9eef4; }
      td div + div { margin-top: 0.7mm; }
      thead { display: table-header-group; }
      tr { break-inside: avoid; }
      @media print { body { padding: 0; } button { display: none; } }
    </style>
    <h1>Kelionės lapai buhalterijai</h1>
    <p><button onclick="window.print()">Spausdinti arba išsaugoti PDF</button></p>
    <table>
      <colgroup>${groups.map(([, width]) => '<col style="width:' + (100 * width / totalWidth) + '%">').join('')}</colgroup>
      <thead><tr>${groups.map(([label]) => '<th scope="col">' + escapeHtml(label) + '</th>').join('')}</tr></thead>
      <tbody>${data.map((row, rowIndex) => '<tr>' + groups.map(([label, , indexes]) => '<td>' + indexes
        .filter(i => row[i] != null && row[i] !== '')
        .map(i => indexes.length === 1 && (!selected || selected.size <= 12 || head[i] === label) ? cellContent(row[i], i, rowIndex)
          : '<div><strong>' + escapeHtml(head[i]) + '</strong> ' + cellContent(row[i], i, rowIndex) + '</div>')
        .join('') + '</td>').join('') + '</tr>').join('')}</tbody>
    </table></html>`;
}
