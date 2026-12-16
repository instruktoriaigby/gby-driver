import { exportPayrollWorkbook, importPayrollWorkbook } from './keliones-payroll-workbook.js';
import { defaultAccountingColumns, downloadAccountingCsv, payrollColumns } from './keliones-accounting.js';

const shortDate = new Intl.DateTimeFormat('lt', { dateStyle: 'short', timeZone: 'Europe/Vilnius' });
const displayEuro = new Intl.NumberFormat('lt', { style: 'currency', currency: 'EUR' });
function payrollUrl(id) {
  const url = new URL(location.href);
  url.search = '';
  url.hash = '';
  url.searchParams.set('journeyPayroll', id);
  return url.href;
}

const errorText = error => ({
  payroll_selection: 'Pasirinkite nuo 1 iki 100 vieno parko uždarytų reisų.',
  payroll_manager: 'Pasirinkite aktyvų vilkikų parko vadybininką su susieta paskyra.',
  payroll_values: 'Patikrinkite visų reisų tarifus ir priedus.',
  payroll_trip_changed: 'Reisas arba jo atlygio duomenys pasikeitė. Sukurkite atnaujintą paketą.',
  payroll_incomplete: 'Vadybininkas dar neįrašė tarifų ir priedų.',
  payroll_line_filled: 'Šią eilutę jau išsaugojo kitas vadybininkas. Atnaujinkite lentelę.',
  payroll_fines_changed: 'Pasikeitė baudų duomenys. Atsisiųskite atnaujintą lentelę ir patikrinkite sprendimus.',
  payroll_workbook_closed: 'Šis paketas jau užpildytas.',
  payroll_workbook_format: 'Pasirinkite iš šio paketo atsisiųstą .xlsx lentelę ir išlaikykite jos lapus bei antraštes.',
  payroll_workbook_package: 'Failas priklauso kitam paketui arba pakeisti jo paketo duomenys.',
  payroll_workbook_rows: 'Lentelė turi apimti visas ir tik šio paketo neužpildytas eilutes. Atsisiųskite naują lentelę.',
  payroll_recipients: 'Įveskite nuo 1 iki 10 galiojančių el. pašto adresų.',
  journey_forbidden: 'Šis ataskaitų paketas jūsų paskyrai nepasiekiamas.'
})[error?.message] || 'Nepavyko atlikti veiksmo. Bandykite dar kartą.';

const fleetNames = { truck: 'Vilkikų parkas', car_transporter: 'Autovežių parkas' };
const maxReports = 100;

export function initPayrollSetup({ find, rpc, mode, instructorFleet, loadSelection }) {
  const button = find('PayrollCreate');
  const dialog = find('PayrollSetup');
  const form = dialog.querySelector('form');
  const fleet = find('PayrollFleet');
  const fleetLabel = find('PayrollFleetLabel');
  const status = find('PayrollSetupStatus');
  const submit = form.querySelector('[type=submit]');
  const cancel = find('PayrollCancel');
  const groups = new Map();
  let busy = false;
  let loadVersion = 0;
  let closedTotal = 0;
  let openTotal = 0;
  find('PayrollHistory').href = payrollUrl('all');
  button.textContent = mode === 'truck' ? 'Paruošti vadybininkų lentelę' : 'Siųsti CSV ir ataskaitas';
  cancel.addEventListener('click', () => dialog.close());
  dialog.addEventListener('cancel', event => { if (busy) event.preventDefault(); });
  dialog.addEventListener('close', () => { loadVersion++; });

  function selectFleet() {
    const selected = fleet.value;
    const ids = groups.get(selected) || [];
    const truck = selected === 'truck';
    const canSubmit = ids.length > 0 && ids.length <= maxReports;
    submit.disabled = true;
    submit.textContent = truck ? 'Sukurti paketą' : 'Paruošti siuntimui';
    if (!ids.length) {
      status.textContent = openTotal && !closedTotal ? 'Visi pažymėti reisai dar neuždaryti.'
        : 'Tarp pažymėtų reisų nėra uždarytų reisų, kuriuos galima įtraukti į paketą.';
      return;
    }
    const excluded = [
      openTotal ? 'Neuždarytų reisų – ' + openTotal + '.' : '',
      closedTotal > ids.length ? 'Uždarytų reisų už šio paketo ribų – ' + (closedTotal - ids.length) + '.' : ''
    ].filter(Boolean).join(' ');
    const summary = fleetNames[selected] + ' · Uždarytų reisų – ' + ids.length + '.';
    status.textContent = [summary, excluded, canSubmit ? '' : 'Vienam paketui pažymėkite iki 100 reisų.'].filter(Boolean).join(' ');
    submit.disabled = !canSubmit;
  }

  fleet.addEventListener('change', selectFleet);
  button.addEventListener('click', async () => {
    const request = ++loadVersion;
    groups.clear();
    fleetLabel.hidden = true;
    fleet.disabled = true;
    submit.disabled = true;
    status.textContent = 'Tikrinami pažymėti reisai…';
    dialog.showModal();
    try {
      const rows = await loadSelection();
      if (!dialog.open || request !== loadVersion) return;
      const closed = rows.filter(row => row.ended_at);
      closedTotal = closed.length;
      openTotal = rows.length - closedTotal;
      for (const key of Object.keys(fleetNames)) {
        if (instructorFleet && key !== instructorFleet) continue;
        const ids = closed.filter(row => row.transport_mode === key).map(row => row.id);
        if (ids.length) groups.set(key, ids);
      }
      fleet.replaceChildren(...[...groups].map(([key, ids]) => new Option(fleetNames[key] + ' · ' + ids.length, key)));
      if (groups.has(mode)) fleet.value = mode;
      fleetLabel.hidden = groups.size < 2;
      fleet.disabled = fleetLabel.hidden;
      selectFleet();
    } catch (error) {
      if (dialog.open && request === loadVersion) status.textContent = errorText(error);
    }
  });
  form.addEventListener('submit', async event => {
    event.preventDefault();
    if (busy || submit.disabled) return;
    const selected = fleet.value;
    const ids = groups.get(selected);
    busy = submit.disabled = cancel.disabled = fleet.disabled = true;
    status.textContent = 'Ruošiamos ataskaitos…';
    try {
      const id = await rpc('journey_payroll_create', {
        p_ids: ids, p_fleet: selected, p_manager_id: null
      });
      location.assign(payrollUrl(id));
    } catch (error) {
      const message = errorText(error);
      selectFleet();
      status.textContent += ' ' + message;
      busy = cancel.disabled = false;
      fleet.disabled = fleetLabel.hidden;
    }
  });
}

export async function initJourneyPayroll(supabase, id) {
  const find = name => document.getElementById('payroll' + name);
  const status = find('Status');
  const values = find('Values');
  const send = find('Send');
  const recipients = find('Recipients');
  const fileInput = find('File');
  const submitImport = find('SubmitImport');
  if (id === 'all') {
    const [{ data, error }, { data: readyIds }] = await Promise.all([
      supabase.rpc('journey_payroll_list'), supabase.rpc('journey_payroll_ready_ids')
    ]);
    status.textContent = error ? errorText(error) : data.length ? '' : 'Išsaugotų paketų nėra.';
    for (const batch of data ?? []) {
      const li = document.createElement('li');
      const link = document.createElement('a');
      link.href = payrollUrl(batch.id);
      link.className = 'block rounded-lg border border-slate-700 p-3 text-blue-200 hover:bg-slate-800';
      link.textContent = [
        shortDate.format(new Date(batch.created_at)), batch.fleet === 'truck' ? 'Vilkikų parkas' : 'Autovežių parkas',
        batch.trip_count + ' reis.', readyIds?.includes(batch.id) ? '❗ Pateikta sistemoje'
          : batch.completed ? 'Paruošta' : 'Laukiama vadybininkų'
      ].filter(Boolean).join(' · ');
      li.append(link);
      find('History').append(li);
    }
    return;
  }
  find('Back').href = payrollUrl('all');
  async function rpc(name, args = {}) {
    const { data, error } = await supabase.rpc('journey_payroll_' + name, { p_id: id, ...args });
    if (error) throw error;
    return data;
  }
  function cell(parent, tag, content) {
    const node = document.createElement(tag);
    node.className = 'border-b border-slate-700 p-2';
    if (typeof content === 'string') node.textContent = content;
    else node.append(content);
    if (tag === 'th') node.scope = 'col';
    parent.append(node);
  }
  function numberInput(label, amount) {
    const input = document.createElement('input');
    input.type = 'number';
    input.min = '0';
    input.max = '99999999.99';
    input.step = '0.01';
    input.required = true;
    input.value = amount ?? '';
    input.setAttribute('aria-label', label);
    input.className = 'w-32 rounded border border-slate-600 bg-slate-800 p-2';
    return input;
  }
  function lineEditor(tr, row) {
    const rate = numberInput('Dienos uždarbis (EUR/d.) · ' + row.driver);
    const adr = numberInput('ADR priedas (EUR) · ' + row.driver);
    const bonus = numberInput('Vadybininko priedas (EUR) · ' + row.driver);
    rate.dataset.payrollField = 'rate';
    adr.dataset.payrollField = 'adr';
    bonus.dataset.payrollField = 'bonus';
    for (const input of [rate, adr, bonus]) cell(tr, 'td', input);
    const decisions = document.createElement('div');
    decisions.className = 'space-y-2';
    const fines = (row.fines ?? []).map(fine => {
      const label = document.createElement('label');
      label.className = 'block';
      const select = document.createElement('select');
      select.required = true;
      select.dataset.payrollField = JSON.stringify([fine.event_key, fine.reviewed_at]);
      select.className = 'ml-2 bg-slate-800 p-1';
      select.append(new Option('Pasirinkite', ''), new Option('Išskaičiuoti', 'yes'), new Option('Neišskaičiuoti', 'no'));
      label.append([fine.source_id || fine.occurred_on, fine.indicator, displayEuro.format(fine.amount_eur)].filter(Boolean).join(' · '), select);
      decisions.append(label);
      return { fine, select };
    });
    cell(tr, 'td', fines.length ? decisions : '—');
    const save = document.createElement('button');
    save.type = 'button';
    save.className = 'rounded bg-teal-700 px-3 py-2';
    save.textContent = 'Išsaugoti eilutę';
    save.addEventListener('click', () => {
      if (![rate, adr, bonus, ...fines.map(({ select }) => select)].every(input => input.reportValidity())) return;
      void perform(tr, async () => {
        await rpc('save_line', { p_journey_id: row.id, p_rate: rate.valueAsNumber, p_adr: adr.valueAsNumber,
          p_bonus: bonus.valueAsNumber, p_fines: fines.map(({ fine, select }) => ({
            event_key: fine.event_key, reviewed_at: fine.reviewed_at, deduct: select.value === 'yes'
          })) });
        await refresh(row.id);
      });
    });
    cell(tr, 'td', save);
  }

  const savedRows = new Map();
  function keepUnsubmittedRows(exceptId) {
    for (const tr of find('Trips').rows) {
      if (!tr.dataset.trip || tr.dataset.trip === exceptId) continue;
      savedRows.set(tr.dataset.trip, new Map([...tr.querySelectorAll('[data-payroll-field]')]
        .map(input => [input.dataset.payrollField, input.value])));
    }
    if (exceptId) savedRows.delete(exceptId);
  }

  let currentBatch;
  let importedLines;

  function render(batch) {
    currentBatch = batch;
    const truck = batch.fleet === 'truck';
    const pending = batch.rows.filter(row => !row.filled);
    const canImport = truck && batch.office && !batch.completed;
    const previewChanged = importedLines && (!canImport || importedLines.size !== pending.length
      || pending.some(row => !importedLines.has(row.id)));
    if (previewChanged) importedLines = undefined;
    const fields = ['Vairuotojas', 'Vilkikas', 'Pradžia', 'Pabaiga', 'Darbo dienos'];
    if (truck) fields.push('Reiso vadybininkas');
    const canDownload = truck && batch.office && batch.completed;
    const details = truck && batch.can_fill && !importedLines;
    if (details) fields.push('Dienos uždarbis (EUR/d.)', 'ADR priedas (EUR)', 'Vadybininko priedas (EUR)', 'Baudos', 'Būsena');
    else if (truck) fields.push('Būsena');
    find('Columns').replaceChildren();
    fields.forEach(label => cell(find('Columns'), 'th', label));
    find('Trips').replaceChildren();
    for (const row of batch.rows) {
      const tr = document.createElement('tr');
      [row.driver, row.truck, shortDate.format(new Date(row.started)), shortDate.format(new Date(row.ended)), row.days]
        .forEach(value => cell(tr, 'td', String(value ?? '')));
      if (truck) cell(tr, 'td', row.manager || '—');
      if (importedLines?.has(row.id)) {
        cell(tr, 'td', 'Paruošta pateikti');
      } else if (details && !row.filled) {
        tr.dataset.trip = row.id;
        lineEditor(tr, row);
        const draft = savedRows.get(row.id);
        if (draft) tr.querySelectorAll('[data-payroll-field]').forEach(input => {
          if (draft.has(input.dataset.payrollField)) input.value = draft.get(input.dataset.payrollField);
        });
      } else if (truck) {
        cell(tr, 'td', row.filled ? 'Pateikta sistemoje' : 'Laukiama duomenų');
        if (details) tr.lastElementChild.colSpan = 5;
      }
      find('Trips').append(tr);
    }
    values.hidden = false;
    find('Link').hidden = !batch.office && !batch.can_fill;
    find('Export').hidden = find('Import').hidden = !canImport;
    find('AccountingCsv').hidden = !canDownload;
    submitImport.hidden = !importedLines;
    find('Back').hidden = !batch.office;
    send.hidden = truck || !batch.office || !batch.completed;
    find('Attachments').textContent = 'Priedai prie laiško · buhalterijos CSV ir spausdinamos reisų ataskaitos';
    find('MailStatus').replaceChildren(...(batch.mail ?? []).map(item => {
      const li = document.createElement('li');
      li.textContent = item.recipient + ' · ' + ({ queued: 'Laukia siuntimo', sent: 'Išsiųsta', failed: 'Siųsti nepavyko' })[item.status];
      return li;
    }));
    status.textContent = batch.completed ? (canDownload
      ? 'Pateikta sistemoje. Buhalterijai galite atsisiųsti CSV.' : 'Paketas paruoštas.') : batch.office
      ? 'Atsisiųskite lentelę ir perduokite ją vadybininkams. Grąžintą .xlsx failą įkelkite į šį paketą.'
      : 'Užpildykite savo reisų eilutes. Jei priedo nėra, įrašykite 0.';
    if (previewChanged) status.textContent = errorText({ message: 'payroll_workbook_rows' });
    else if (importedLines) status.textContent = 'Peržiūrėkite įkeltas eilutes ir spauskite „Pateikti sistemoje“.';
  }
  let busy = false;
  async function refresh(exceptId) {
    keepUnsubmittedRows(exceptId);
    render(await rpc('read'));
  }
  async function perform(form, action) {
    if (busy) return;
    busy = true;
    if (form) form.inert = true;
    try {
      await action();
    } catch (error) {
      status.textContent = errorText(error);
    } finally {
      if (form) form.inert = false;
      busy = false;
    }
  }
  find('Export').addEventListener('click', () => perform(find('Link'), async () => {
    await exportPayrollWorkbook(id, await rpc('workbook'));
    status.textContent = 'Lentelė atsisiųsta. Užpildytą failą įkelkite į šį paketą.';
  }));
  find('AccountingCsv').addEventListener('click', () => perform(find('Link'), async () => {
    const rows = await rpc('submitted_reports');
    if (!rows.length) {
      status.textContent = 'Pakete nėra pateiktų atlygio duomenų.';
      return;
    }
    downloadAccountingCsv(rows, [...defaultAccountingColumns, ...payrollColumns]);
  }));
  find('Import').addEventListener('click', () => { if (!busy) fileInput.click(); });
  fileInput.addEventListener('change', () => perform(find('Link'), async () => {
    const file = fileInput.files[0];
    fileInput.value = '';
    if (!file) return;
    const pending = currentBatch.rows.filter(row => !row.filled);
    importedLines = undefined;
    render(currentBatch);
    let lines;
    try {
      lines = await importPayrollWorkbook(file, id);
    } catch (error) {
      status.textContent = error.message.includes(' · ') ? error.message : errorText(error);
      return;
    }
    const preview = new Map(lines.map(line => [line.id, line]));
    if (preview.size !== pending.length || pending.some(row => !preview.has(row.id))) {
      status.textContent = errorText({ message: 'payroll_workbook_rows' });
      return;
    }
    importedLines = preview;
    render(currentBatch);
  }));
  find('CancelImport').addEventListener('click', () => {
    if (busy) return;
    importedLines = undefined;
    render(currentBatch);
  });
  submitImport.addEventListener('submit', event => {
    event.preventDefault();
    if (!importedLines) return;
    void perform(submitImport, async () => {
      await rpc('import_workbook', { p_lines: [...importedLines.values()] });
      importedLines = undefined;
      await refresh();
    });
  });
  find('Refresh').addEventListener('click', () => perform(null, () => refresh()));
  send.addEventListener('submit', event => {
    event.preventDefault();
    if (!window.confirm('Patvirtinti ataskaitų siuntimą šiais adresais?\n' + recipients.value)) return;
    void perform(send, async () => {
      await rpc('confirm_send', { p_recipients: recipients.value.split(',').map(address => address.trim()) });
      await refresh();
      recipients.value = '';
      status.textContent = 'Laiškas įtrauktas į siuntimo eilę.';
    });
  });
  await perform(null, refresh);
}
