import { calculateJourneyBonuses, journeyWorkDays } from './keliones-metrics.js';

const logoUrl = new URL('../../assets/gby-letterhead-logo.png', import.meta.url).href;
const formatDate = new Intl.DateTimeFormat('lt-LT', {
  dateStyle: 'short', timeStyle: 'short', timeZone: 'Europe/Vilnius'
});
const formatFileDate = new Intl.DateTimeFormat('sv-SE', {
  dateStyle: 'short', timeStyle: 'short', timeZone: 'Europe/Vilnius', hourCycle: 'h23'
});
const formatNumber = new Intl.NumberFormat('lt-LT', { maximumFractionDigits: 3 });
const formatRate = new Intl.NumberFormat('lt-LT', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const countries = new Intl.DisplayNames('lt-LT', { type: 'region' });
const expenseTypes = {
  fuel: 'Kuras', adblue: 'AdBlue', road: 'Kelių mokestis', bridge: 'Tilto mokestis',
  tunnel: 'Tunelio mokestis', fine: 'Bauda', parking: 'Stovėjimas', wash: 'Plovykla',
  service: 'Servisas', other: 'Kita'
};
const paymentMethods = {
  fuel_card: 'Kuro kortelė', ew_credit: 'EW kreditinė', personal: 'Asmeniniai pinigai'
};

function escapeHtml(text) {
  return String(text ?? '').replaceAll('&', '&amp;').replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;').replaceAll('"', '&quot;').replaceAll("'", '&#39;');
}

const numeric = value => value == null || value === '' ? null : Number(value);
const quantity = (value, unit) => Number.isFinite(numeric(value)) ? formatNumber.format(value) + ' ' + unit : '—';
const rate = value => Number.isFinite(numeric(value)) ? formatRate.format(value) + ' l/100 km' : '—';
const date = value => value ? formatDate.format(new Date(value)) : '—';

export function compensationRemainder(amount, compensatedAmount) {
  return (Math.round(amount * 100) - Math.round(compensatedAmount * 100)) / 100;
}

export function reportResults({ journey, fuel_purchased: fuelPurchased }) {
  const progress = journey.ended_at ? null : journey.report_progress;
  const endOdometer = numeric(journey.ended_at ? journey.end_odometer : progress?.odometer);
  const endFuel = numeric(journey.ended_at ? journey.end_fuel : progress?.fuel);
  const startOdometer = numeric(journey.start_odometer);
  const startFuel = numeric(journey.start_fuel);
  const purchased = numeric(journey.fuel_purchased_override ?? fuelPurchased);
  const stolen = journey.fuel_theft_count > 0 ? numeric(journey.fuel_stolen_liters) ?? 0 : 0;
  const distance = startOdometer !== null && endOdometer !== null ? endOdometer - startOdometer : null;
  const consumed = startFuel !== null && endFuel !== null && purchased !== null
    ? Math.round((startFuel + purchased - endFuel + stolen) * 1000) / 1000 : null;
  const actualRate = distance > 0 && consumed !== null ? consumed * 100 / distance : null;
  const boardRate = numeric(journey.ended_at ? journey.report_board_l100 : progress?.board_l100);
  const eco = numeric(journey.ended_at ? journey.report_eco_score : progress?.eco_score);
  const rateDifference = boardRate !== null && actualRate !== null ? boardRate - actualRate : null;
  return { progress, endOdometer, endFuel, purchased, distance, consumed, actualRate, boardRate, rateDifference, eco };
}

const identityFields = [
  ['truck', 'Vilkikas'], ['driver', 'Vairuotojas'], ['fleet', 'Parkas'], ['coDriver', 'Antras vairuotojas']
];
const readingFields = [['date', 'Data ir laikas'], ['odometer', 'Odometras'], ['fuel', 'Bendras kuro likutis']];
const resultFields = [
  ['distance', 'Nuvažiuotas atstumas'], ['purchased', 'Įpilta kuro'],
  ['stolen', 'Pavogta kuro'], ['consumed', 'Iš viso sunaudota kuro'], ['eco', 'Ekobalas'],
  ['ecoBonus', 'Ekopriedas'], ['distanceBonus', 'Priedas už kilometrus']
];
const rateFields = [
  ['board', 'Pagal borto kompiuterį'], ['actual', 'Faktinės sąnaudos'], ['difference', 'Skirtumas (borto − faktinės)']
];
const purchaseFields = [
  ['purchaseDate', 'Data ir laikas', 18], ['purchaseType', 'Pirkimas', 24], ['purchaseCountry', 'Šalis', 13],
  ['purchaseVolume', 'Kiekis', 10], ['purchaseAmount', 'Suma', 17], ['purchasePayment', 'Atsiskaitymas', 18]
];

export const journeyPdfFields = [
  ...identityFields, ...readingFields, ...resultFields, ...rateFields,
  ...purchaseFields.map(([key, label]) => [key, 'Pirkimai · ' + label])
];

const isSelected = (fields, key) => !fields || fields.has(key);

function reportPage(row, fields, warningMarkup, letterheadUrl = logoUrl) {
  const j = row.journey;
  const { progress, endOdometer, endFuel, purchased, distance, consumed, actualRate, boardRate, rateDifference, eco } = reportResults(row);
  const ecoDays = j.ended_at ? journeyWorkDays(j.started_at, j.ended_at) : null;
  const bonus = calculateJourneyBonuses(j, j.journey_bonus_summary, ecoDays);
  const closingLabel = j.ended_at ? 'Pabaiga' : 'Tarpinis matavimas';
  const brandCode = j.truck_brand || progress?.truck_brand;
  const brand = { mercedes_benz: 'Mercedes-Benz', man: 'MAN', scania: 'Scania', volvo: 'Volvo', renault: 'Renault' }[brandCode];
  const transportMode = j.transport_mode || progress?.transport_mode;
  const fleet = { truck: 'Vilkikų parkas', car_transporter: 'Autovežių parkas' }[transportMode];
  const tripRow = (label, start, end) => '<tr><th scope="row">' + label + '</th><td>' + start + '</td><td>' + end + '</td></tr>';
  const resultRow = (label, value) => '<tr><th scope="row">' + label + '</th><td>' + value + '</td></tr>';
  const identity = {
    truck: [j.truck_number, brand].filter(Boolean).join(' · '), driver: j.driver_name, fleet, coDriver: j.co_driver_name
  };
  const readings = {
    date: [date(j.started_at), date(j.ended_at || progress?.measured_at)],
    odometer: [quantity(j.start_odometer, 'km'), quantity(endOdometer, 'km')],
    fuel: [quantity(j.start_fuel, 'l'), quantity(endFuel, 'l')]
  };
  const results = {
    distance: quantity(distance, 'km'), purchased: quantity(purchased, 'l'),
    stolen: j.fuel_theft_count > 0 ? quantity(j.fuel_stolen_liters, 'l') : null, consumed: quantity(consumed, 'l'),
    eco: eco === null ? '—' : formatNumber.format(eco),
    ecoBonus: bonus.daily === null ? null : quantity(bonus.eco, 'EUR') + ' (tarifas ' + quantity(bonus.daily, 'EUR/d.') + ')',
    distanceBonus: ecoDays === null ? null : quantity(bonus.distance, 'EUR')
  };
  const rates = { board: rate(boardRate), actual: rate(actualRate), difference: rate(rateDifference) };
  const identityRows = identityFields.filter(([key]) => isSelected(fields, key) && identity[key])
    .map(([key, label]) => '<div><dt>' + label + '</dt><dd>' + escapeHtml(identity[key])
      + (key === 'driver' || key === 'coDriver' ? warningMarkup(j, identity[key], key === 'driver' ? j.driver_id : undefined) : '')
      + '</dd></div>').join('');
  const readingRows = readingFields.filter(([key]) => isSelected(fields, key))
    .map(([key, label]) => tripRow(label, ...readings[key])).join('');
  const rowsFrom = (definitions, values) => definitions.filter(([key]) => isSelected(fields, key) && values[key] != null)
    .map(([key, label]) => resultRow(label, values[key])).join('');
  const resultRows = rowsFrom(resultFields, results);
  const rateRows = rowsFrom(rateFields, rates);
  return `
    <article class="sheet">
      <header class="letterhead"><img src="${escapeHtml(letterheadUrl)}" alt="GBY"></header>
      <main>
        <h1>Kelionės lapas</h1>
        <p class="caption">${j.ended_at ? 'Užbaigto reiso ataskaita' : 'Tarpinė reiso ataskaita'}</p>
        ${identityRows ? '<dl class="identity">' + identityRows + '</dl>' : ''}
        ${readingRows ? `<h2>Reiso rodmenys</h2>
        <table>
          <thead><tr><th scope="col">Rodmuo</th><th scope="col">Pradžia</th><th scope="col">${closingLabel}</th></tr></thead>
          <tbody>${readingRows}</tbody>
        </table>` : ''}
        ${resultRows ? '<h2>Vairuotojo rezultatai</h2><table><tbody>' + resultRows + '</tbody></table>' : ''}
        ${rateRows ? '<h2>Kuro sąnaudų palyginimas</h2><table><tbody>' + rateRows + '</tbody></table>' : ''}
        ${isSelected(fields, 'actual') ? '<p class="note">Faktinės sąnaudos = (įpilta + pradžios likutis − pabaigos likutis + pavogta) × 100 / nuvažiuotas atstumas.</p>' : ''}
        ${!j.ended_at && isSelected(fields, 'date') ? '<p class="note">Išlaidos įtrauktos iki ' + date(row.cutoff_at) + '.</p>' : ''}
      </main>
      <footer>
        <div class="footer-name"><strong>UAB „GBY“</strong><i>www.gby.lt</i></div>
        <div class="footer-details">
          <div>Pramonės g. 30-4, LT-72320 Tauragė<br>+370 678 30967 / info@gby.lt</div>
          <div><b>Įmonės kodas</b> 179435940<br><b>PVM mok. kodas</b> LT794359418</div>
          <div><b>A/s (IBAN)</b> LT97 4010 0510 0340 1216<br><b>Bankas</b> Luminor Bank AS Lietuvos skyrius<br><b>SWIFT kodas</b> AGBLLT2X</div>
        </div>
      </footer>
    </article>`;
}

function reportTitle(rows, fields) {
  if (rows.length === 0) return 'Keliones-lapai';
  if (rows.length > 1) return 'Keliones-lapai_' + rows.length + '-reisai';
  const [{ journey, cutoff_at }] = rows;
  const timestamp = journey.ended_at || journey.report_progress?.measured_at || cutoff_at;
  const when = timestamp ? new Date(timestamp) : null;
  const datePart = isSelected(fields, 'date') && when && Number.isFinite(when.getTime())
    ? formatFileDate.format(when).replace(' ', '_').replace(':', '-') : '';
  const truck = isSelected(fields, 'truck') ? String(journey.truck_number ?? '').toUpperCase().replace(/[^A-Z0-9]/g, '') : '';
  const title = journey.ended_at ? 'Keliones-lapas' : 'Tarpinis-keliones-lapas';
  return [title, truck, datePart].filter(Boolean).join('_');
}

function purchasesPage({ journey, cutoff_at, expenses = [] }, fields, warningMarkup) {
  const columns = purchaseFields.filter(([key]) => isSelected(fields, key));
  if (!columns.length) return '';
  const totalWidth = columns.reduce((sum, [, , width]) => sum + width, 0);
  const amountClass = key => ['purchaseVolume', 'purchaseAmount'].includes(key) ? ' class="purchase-amount"' : '';
  const caption = [
    isSelected(fields, 'truck') && journey.truck_number ? escapeHtml(journey.truck_number) : '',
    isSelected(fields, 'driver') && journey.driver_name
      ? escapeHtml(journey.driver_name) + warningMarkup(journey, journey.driver_name, journey.driver_id) : '',
    isSelected(fields, 'date') ? escapeHtml(date(journey.started_at) + ' – ' + date(cutoff_at || journey.ended_at)) : ''
  ].filter(Boolean).join(' · ');
  const body = expenses.map(entry => {
    const label = escapeHtml(expenseTypes[entry.expense_type] || entry.expense_type);
    const description = entry.description ? '<br>' + escapeHtml(entry.description) : '';
    const amount = entry.compensated_amount ?? entry.amount;
    const remainder = compensationRemainder(entry.amount, amount);
    const compensation = 'Kompensuoti ' + formatRate.format(amount) + ' ' + escapeHtml(entry.currency)
      + (remainder > 0 ? '<br>Vairuotojo dengiama dalis · ' + formatRate.format(remainder) + ' ' + escapeHtml(entry.currency) : '');
    const approval = entry.payment_method === 'personal' || entry.expense_type === 'fine'
      ? '<br><span class="purchase-approval">' + (entry.approved_at
        ? (entry.approval_decision === 'do_not_compensate' ? 'Nekompensuoti' : compensation)
          + ' · ' + escapeHtml(entry.approved_by_name) + ' · ' + date(entry.approved_at)
        : 'Laukia patvirtinimo') + '</span>' : '';
    const values = {
      purchaseDate: date(entry.recorded_at), purchaseType: label + description,
      purchaseCountry: escapeHtml(entry.country ? countries.of(entry.country) : '—'),
      purchaseVolume: quantity(entry.quantity_liters, 'l'),
      purchaseAmount: entry.amount == null ? '—' : formatRate.format(entry.amount) + ' ' + escapeHtml(entry.currency),
      purchasePayment: escapeHtml(paymentMethods[entry.payment_method] || entry.payment_method) + approval
    };
    return '<tr>' + columns.map(([key]) => '<td' + amountClass(key) + '>' + values[key] + '</td>').join('') + '</tr>';
  }).join('');
  return `<article class="sheet purchase-sheet">
    <h1>Pirkimų sąrašas</h1>
    ${caption ? '<p class="caption">' + caption + '</p>' : ''}
    ${body ? `<table class="purchases">
      <colgroup>${columns.map(([, , width]) => '<col style="width:' + (100 * width / totalWidth) + '%">').join('')}</colgroup>
      <thead><tr>${columns.map(([key, label]) => '<th scope="col"' + amountClass(key) + '>' + label + '</th>').join('')}</tr></thead>
      <tbody>${body}</tbody>
    </table>` : '<p>Pirkimų nėra.</p>'}
  </article>`;
}

function reportPages(row, fields, warningMarkup, letterheadUrl) {
  const journeyFields = [...identityFields, ...readingFields, ...resultFields, ...rateFields];
  return (journeyFields.some(([key]) => isSelected(fields, key)) ? reportPage(row, fields, warningMarkup, letterheadUrl) : '')
    + purchasesPage(row, fields, warningMarkup);
}

function reportDocument(title, pages = '') {
  return `<!doctype html>
  <html lang="lt"><head><meta charset="utf-8"><title>${escapeHtml(title)}</title>
    <style>
      @page { size: A4 portrait; margin: 0; }
      @page purchases { size: A4 portrait; margin: 16mm 20mm; }
      * { box-sizing: border-box; }
      body { margin: 0; font: 10pt Arial, sans-serif; color: #17212e; }
      .sheet { width: 210mm; height: 296.5mm; padding: 21mm 20mm 37mm; position: relative; overflow: hidden; break-after: page; }
      .sheet:last-child { break-after: auto; }
      .letterhead { position: absolute; top: 11mm; right: 11mm; }
      .letterhead img { display: block; width: 49.56mm; height: auto; }
      main { padding-top: 21mm; }
      h1 { margin: 0 0 1mm; font-size: 23pt; color: #141c26; }
      .caption { margin: 0 0 6mm; color: #455364; }
      .identity { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1fr); gap: 2mm 6mm; margin: 0 0 7mm; }
      .identity div { overflow-wrap: anywhere; }
      dt { color: #455364; font-size: 9pt; }
      dd { margin: 0.75mm 0 0; font-weight: bold; }
      h2 { font-size: 12pt; margin: 5mm 0 2mm; }
      table { border-collapse: collapse; width: 100%; }
      th, td { padding: 2mm 2.5mm; text-align: left; border-bottom: 1px solid #c9d1db; }
      tbody th { font-weight: normal; width: 48%; }
      td { font-variant-numeric: tabular-nums; }
      thead th { border-bottom-color: #768496; }
      .purchase-sheet { height: auto; min-height: 296.5mm; overflow: visible; padding-bottom: 21mm; }
      .purchases { table-layout: fixed; }
      .purchases thead { display: table-header-group; }
      .purchases tr { break-inside: avoid; }
      .purchases td { vertical-align: top; overflow-wrap: anywhere; }
      .purchase-amount { text-align: right; }
      .purchase-approval { color: #455364; font-size: 8.5pt; }
      .note { margin: 3mm 0 0; font-size: 8.5pt; color: #455364; }
      footer { position: absolute; left: 12mm; right: 12mm; bottom: 13mm; color: #000; font-size: 8pt; }
      .footer-name { display: flex; justify-content: space-between; margin: 0 2mm 2mm; }
      .footer-details { border-block: 1px solid #000; display: grid; grid-template-columns: 29% 27% 44%; }
      .footer-details div { padding: 2mm; }
      .footer-details div + div { border-left: 1px solid #000; }
      .print-action { position: sticky; top: 0; z-index: 1; padding: 12px; text-align: center; background: #e2e8f0; }
      @media screen { body { background: #e2e8f0; } .sheet { margin: 12px auto; background: white; } }
      @media print {
        .print-action { display: none; }
        .purchase-sheet { page: purchases; width: auto; min-height: 0; padding: 0; }
      }
    </style>
  </head><body><div class="print-action">
    <button type="button" onclick="window.print()">Spausdinti arba išsaugoti PDF</button>
    <span role="status"></span>
  </div>
  ${pages}</body></html>`;
}

export function journeyReportHtml(rows, selectedFields, warningMarkup = () => '', letterheadUrl) {
  const fields = selectedFields ? new Set(selectedFields) : null;
  return reportDocument(reportTitle(rows, fields), rows.map(row => reportPages(row, fields, warningMarkup, letterheadUrl)).join(''));
}

export function printJourneyReports(rows, loadExpenses, preview = window.open('', '_blank'), selectedFields, warningMarkup = () => '') {
  if (!preview) return false;
  const fields = selectedFields ? new Set(selectedFields) : null;
  const includePurchases = purchaseFields.some(([key]) => isSelected(fields, key));
  preview.opener = null;
  const document = preview.document;
  document.open();
  document.write(reportDocument(reportTitle(rows, fields)));
  document.close();
  const printButton = document.querySelector('.print-action button');
  const status = document.querySelector('.print-action [role="status"]');
  printButton.disabled = true;
  status.textContent = ' Ruošiama PDF peržiūra…';

  const batchSize = 8;
  let offset = 0;
  async function renderBatch() {
    if (preview.closed) return;
    try {
      const batch = rows.slice(offset, offset + batchSize);
      const ready = loadExpenses && includePurchases ? await Promise.all(batch.map(async row => ({
        ...row, expenses: await loadExpenses(row)
      }))) : batch;
      if (preview.closed) return;
      document.body.insertAdjacentHTML('beforeend', ready.map(row => reportPages(row, fields, warningMarkup)).join(''));
      offset += batch.length;
      if (offset < rows.length) {
        preview.setTimeout(renderBatch, 0);
      } else {
        status.textContent = '';
        printButton.disabled = false;
      }
    } catch (error) {
      console.error('Journey PDF preview:', error);
      status.textContent = ' Nepavyko paruošti PDF peržiūros.';
    }
  }
  preview.setTimeout(renderBatch, 0);
  return true;
}
