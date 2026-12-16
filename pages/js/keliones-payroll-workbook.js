import { loadJourneySpreadsheet } from './keliones-incident-files.js';

const tripsSheet = 'Reisai';
const finesSheet = 'Baudos';
const metadataSheet = 'Paketas';
const tripHeaders = ['Vilkikas', 'Vairuotojas', 'Pradžia', 'Pabaiga', 'Darbo dienos', 'Reiso vadybininkas',
  'Dienos tarifas (EUR/d.)', 'ADR priedas (EUR)', 'Vadybininko priedas (EUR)', 'Reiso ID'];
const fineHeaders = ['Vilkikas', 'Vairuotojas', 'Data', 'Įvykio ID', 'Priežastis', 'Bauda (EUR)',
  'Išskaičiuoti? (Taip / Ne)', 'Reiso ID', 'Baudos ID', 'Patvirtinimo versija'];
const date = new Intl.DateTimeFormat('lt', { dateStyle: 'short', timeZone: 'Europe/Vilnius' });
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;

export async function exportPayrollWorkbook(id, { rows, fines }) {
  const XLSX = await loadJourneySpreadsheet();
  const workbook = XLSX.utils.book_new();
  const tripRows = new Map(rows.map(row => [row.id, row]));
  function append(name, values, widths, hiddenFrom = widths.length) {
    const sheet = XLSX.utils.aoa_to_sheet(values);
    sheet['!cols'] = widths.map((wch, index) => ({ wch, hidden: index >= hiddenFrom }));
    XLSX.utils.book_append_sheet(workbook, sheet, name);
  }
  append(tripsSheet, [tripHeaders, ...rows.map(row => [
    row.truck, row.driver, date.format(new Date(row.started)), date.format(new Date(row.ended)), row.days,
    row.manager, null, null, null, row.id
  ])], [14, 30, 14, 14, 14, 28, 23, 21, 28, 36], 9);
  append(finesSheet, [fineHeaders, ...fines.map(fine => {
    const trip = tripRows.get(fine.trip);
    return [trip.truck, trip.driver, fine.date, fine.source, fine.reason, fine.amount, null,
      fine.trip, JSON.stringify(fine.key), fine.reviewed];
  })], [14, 30, 14, 17, 40, 16, 29, 36, 36, 36], 7);
  append('Pildymas', [
    ['Užpildykite kiekvieno reiso dienos tarifą, ADR ir vadybininko priedus. Jei priedo nėra, įrašykite 0.'],
    ['Jei lape „Baudos“ yra įrašų, prie kiekvieno įrašykite Taip arba Ne.'],
    ['Išsaugokite .xlsx failą ir grąžinkite ataskaitų paketą paruošusiam darbuotojui.']
  ], [119]);
  append(metadataSheet, [['GBY-PAYROLL-1', id]], [24, 36]);
  XLSX.utils.book_set_sheet_visibility(workbook, metadataSheet, 1);
  XLSX.writeFile(workbook, 'reisu-paketas-' + id.slice(0, 8) + '.xlsx');
}

function workbookRows(XLSX, workbook, name, headers) {
  const sheet = workbook.Sheets[name];
  if (!sheet?.['!ref']) throw new Error('payroll_workbook_format');
  const range = XLSX.utils.decode_range(sheet['!ref']);
  if (range.e.r > 5000 || range.e.c > 30) throw new Error('payroll_workbook_format');
  const [actual, ...values] = XLSX.utils.sheet_to_json(sheet, { header: 1, raw: true, blankrows: false });
  if (!headers.every((header, index) => actual?.[index] === header)) throw new Error('payroll_workbook_format');
  return values;
}

function amount(value, plate, field) {
  const text = String(value ?? '').trim().replace(',', '.');
  if (!/^\d{1,8}(?:\.\d{1,2})?$/.test(text)) {
    throw new Error((plate || 'Reisas') + ' · patikrinkite lauką „' + field + '“. Nurodykite sumą arba 0.');
  }
  return Number(text);
}

export function parsePayrollWorkbook(XLSX, contents, id) {
  let workbook;
  try {
    workbook = XLSX.read(contents, { cellFormula: false, cellHTML: false, sheetRows: 5002 });
  } catch {
    throw new Error('payroll_workbook_format');
  }
  const metadata = workbook.Sheets[metadataSheet];
  if (metadata?.A1?.v !== 'GBY-PAYROLL-1' || metadata.B1?.v !== id) {
    throw new Error('payroll_workbook_package');
  }
  const lines = new Map();
  for (const row of workbookRows(XLSX, workbook, tripsSheet, tripHeaders)) {
    const [plate, , , , , , rate, adr, bonus, trip] = row;
    if (!uuid.test(trip) || lines.has(trip)) throw new Error('payroll_workbook_rows');
    lines.set(trip, { id: trip, rate: amount(rate, plate, tripHeaders[6]),
      adr: amount(adr, plate, tripHeaders[7]), bonus: amount(bonus, plate, tripHeaders[8]), fines: [] });
  }
  for (const row of workbookRows(XLSX, workbook, finesSheet, fineHeaders)) {
    const [plate, , , source, , , decision, trip, key, reviewed] = row;
    const line = lines.get(trip);
    if (!line || typeof key !== 'string' || typeof reviewed !== 'string') throw new Error('payroll_workbook_format');
    const value = String(decision ?? '').trim().toLowerCase();
    if (value !== 'taip' && value !== 'ne') {
      throw new Error([plate, source].filter(Boolean).join(' · ') + ' · baudos lape įrašykite „Taip“ arba „Ne“.');
    }
    let eventKey;
    try { eventKey = JSON.parse(key); } catch { throw new Error('payroll_workbook_format'); }
    if (!Array.isArray(eventKey) || !Number.isFinite(Date.parse(reviewed))) throw new Error('payroll_workbook_format');
    line.fines.push({ event_key: eventKey, reviewed_at: reviewed, deduct: value === 'taip' });
  }
  return [...lines.values()];
}

export async function importPayrollWorkbook(file, id) {
  if (!/\.xlsx$/i.test(file.name) || file.size > 2 * 1024 * 1024) throw new Error('payroll_workbook_format');
  const XLSX = await loadJourneySpreadsheet();
  return parsePayrollWorkbook(XLSX, await file.arrayBuffer(), id);
}
