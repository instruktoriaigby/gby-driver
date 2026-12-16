import { downloadTableCsv } from './keliones-accounting.js';
import { readIncidentFile } from './keliones-incident-files.js';
import { vilniusCalendarDay } from './keliones-metrics.js';
import { incidentYear } from './keliones-incident-warnings.js';

const today = () => new Date(vilniusCalendarDay(Date.now()) * 86400000).toISOString().slice(0, 10);

export function initJourneyOffice({ find, tr, supabase, rpc, allRows, canEditTrip, canImportToyota, refresh, updateReviewBadges, driverWarnings, driverNameLink, selectedId }) {
  const importPanel = find('IncidentImport');
  const importForm = importPanel.querySelector('form');
  const importStatus = importPanel.querySelector('[data-import-status]');
  const importAlerts = importPanel.querySelector('[data-import-alerts]');
  const importApply = importPanel.querySelector('[data-import-apply]');
  const importResults = importPanel.querySelector('[data-import-results]');
  const importPreview = importForm.querySelector('button[type="submit"]');
  const claimPanel = find('ClaimPanel');
  const reportForm = claimPanel.querySelector('form');
  const reportStatus = claimPanel.querySelector('[data-claim-report-status]');
  const reportResults = claimPanel.querySelector('[data-claim-report-results]');
  const reportRows = claimPanel.querySelector('[data-claim-report-rows]');
  const reportPrevious = claimPanel.querySelector('[data-claim-prev]');
  const reportNext = claimPanel.querySelector('[data-claim-next]');
  const reportPageLabel = claimPanel.querySelector('[data-claim-page]');
  const reportExport = reportForm.querySelector('[data-claim-export]');
  const tripPanel = find('TripClaims');
  const claimForm = tripPanel.querySelector('form');
  const claimList = tripPanel.querySelector('[data-claim-list]');
  const claimStatus = tripPanel.querySelector('[data-claim-status]');
  const currency = new Intl.NumberFormat(document.documentElement.lang || 'lt', { style: 'currency', currency: 'EUR' });
  let preview, results = [], claimRequest = 0, claimDraft;
  importPanel.hidden = claimPanel.hidden = false;
  const importFields = importForm.elements;
  if (!canImportToyota) importFields.kind.querySelector('[value=toyota_audit]').remove();
  const year = today().slice(0, 4);
  importFields.from.value = year + '-01-01';
  importFields.to.value = year + '-12-31';

  function showImportResults(rows) {
    results = rows;
    const counts = new Map();
    for (const { result } of rows) counts.set(result, (counts.get(result) || 0) + 1);
    importStatus.textContent = ['ready', 'refresh_details', 'imported', 'details_updated', 'duplicate', 'no_plate', 'no_trip', 'audit_no_trip', 'multiple_trips', 'conflict', 'invalid', 'audit_invalid', 'audit_excluded', 'outside_period']
      .filter(key => counts.has(key)).map(key => tr('incidentImport.' + key) + ' – ' + counts.get(key)).join(' · ');
    importResults.hidden = !rows.length;
  }

  function clearPreview() {
    preview = undefined;
    importApply.disabled = true;
    showImportResults([]);
    importAlerts.hidden = true;
    importAlerts.replaceChildren();
  }

  function showIncidentAlerts(alerts) {
    importAlerts.hidden = !alerts.length;
    importAlerts.replaceChildren(...alerts.map(alert => {
      const line = document.createElement('p');
      line.append(driverNameLink(alert.driver_name, alert.year, alert.driver_id, { counts: alert }), ' · ' + alert.year + ' · ',
        tr('summaryFields.trafficAccidents') + ' – ' + alert.traffic_accident_count + ' · ',
        tr('summaryFields.cargoDefects') + ' – ' + alert.cargo_defect_count);
      return line;
    }));
  }

  async function loadIncidentAlerts(rows, sourceRows) {
    const years = [...new Set(rows.filter(row => sourceRows.has(row.row_no)).map(row => Number(row.event_date.slice(0, 4))))];
    if (!years.length) return;
    try {
      showIncidentAlerts(await driverWarnings.records(years));
    } catch {
      importAlerts.hidden = false;
      importAlerts.textContent = tr('incidentHistory.alertError');
    }
  }
  importForm.addEventListener('change', () => {
    clearPreview();
    const toyota = importFields.kind.value === 'toyota_audit';
    for (const field of [importFields.from, importFields.to]) {
      field.closest('label').hidden = field.disabled = toyota;
    }
    if (toyota) importStatus.textContent = tr('toyotaAudits.fullRegister');
  });
  importResults.addEventListener('click', () => downloadTableCsv([
    ['row', 'id', 'status'].map(key => tr('incidentImport.' + key)),
    ...results.map(row => [row.source_row, row.source_id, tr('incidentImport.' + row.result)])
  ], 'ivykiu-importas.csv'));

  function setImportBusy(busy) {
    for (const control of [importFields.kind, importFields.file, importFields.from, importFields.to, importPreview]) {
      control.disabled = busy || control.closest('label')?.hidden === true;
    }
    importApply.disabled = busy || !preview;
  }

  function importIncidents(kind, rows, apply) {
    return kind === 'toyota_audit'
      ? rpc('journey_import_toyota_audits', { p_rows: rows, p_apply: apply })
      : rpc('journey_import_incidents', { p_kind: kind, p_rows: rows, p_apply: apply });
  }
  importForm.addEventListener('submit', async event => {
    event.preventDefault();
    clearPreview();
    setImportBusy(true);
    importStatus.textContent = tr('loading');
    try {
      const { kind: type, file, from, to } = importFields;
      const kind = type.value;
      const audit = kind === 'toyota_audit';
      if (!audit && from.value && to.value && from.value > to.value) {
        importStatus.textContent = tr('claims.invalidDates');
        return;
      }
      const parsed = await readIncidentFile(file.files[0], kind);
      const rows = [];
      const invalid = [...parsed.invalid];
      for (const row of parsed.rows) {
        if (!audit && ((from.value && row.event_date < from.value) || (to.value && row.event_date > to.value))) {
          invalid.push({ source_row: row.row_no, source_id: row.external_id, result: 'outside_period' });
        } else rows.push(row);
      }
      const decisions = rows.length ? await importIncidents(kind, rows, false) : [];
      showImportResults([...decisions, ...invalid]);
      if (!results.length) importStatus.textContent = tr('incidentImport.empty');
      if ((audit && rows.length) || decisions.some(row => row.result === 'ready' || row.result === 'refresh_details')) {
        preview = { kind, rows, invalid };
        if (audit) importStatus.textContent += ' · ' + tr('toyotaAudits.fullRegister');
      }
      else {
        await loadIncidentAlerts(rows, new Set(decisions.filter(row => row.result === 'duplicate').map(row => row.source_row)));
      }
    } catch (error) {
      const reason = ['layout', 'size', 'reader'].includes(error.message) ? error.message : 'error';
      importStatus.textContent = tr('incidentImport.' + reason);
    } finally {
      setImportBusy(false);
    }
  });
  importApply.addEventListener('click', async () => {
    if (!preview) return;
    const { kind, rows, invalid } = preview;
    setImportBusy(true);
    importStatus.textContent = tr('loading');
    try {
      const decisions = await importIncidents(kind, rows, true);
      preview = undefined;
      showImportResults([...decisions, ...invalid]);
      if (kind === 'toyota_audit') {
        importStatus.textContent += ' · ' + tr('toyotaAudits.saved');
        await refresh(selectedId());
        return;
      }
      const changed = new Set(decisions.filter(row => row.result === 'imported' || row.result === 'details_updated')
        .map(row => row.source_row));
      if (changed.size) {
        driverWarnings.refresh();
        const alerts = new Set(decisions.filter(row => changed.has(row.source_row) || row.result === 'duplicate')
          .map(row => row.source_row));
        const [summary] = await Promise.allSettled([
          refresh(selectedId()), loadIncidentAlerts(rows, alerts), updateReviewBadges()
        ]);
        if (summary.status === 'rejected') {
          importStatus.textContent += ' · ' + tr('incidentHistory.refreshError');
        }
      }
    } catch (error) {
      importStatus.textContent = tr('incidentImport.error');
    } finally {
      setImportBusy(false);
    }
  });

  const claimQuery = (filters = {}) => supabase.rpc('journey_claim_review_report', {
    p_from: null, p_to: null, p_status: null, p_driver: null, p_truck: null, p_journey_id: null,
    p_fine_decision: null, p_reason: null, ...filters
  });
  const claimRows = filters => allRows(() => claimQuery(filters));
  const fineLabel = decision => tr('claims.fine.' + (decision || 'pending'));
  const incidentReason = review => [
    tr('claims.accident') + (review.event_key?.[0] === 'manual' ? ' #' + review.event_key[2] : ''),
    review.source_id, review.indicator, review.comment
  ].filter(Boolean).join(' · ');
  function fineReviewForm(claim) {
    const review = claim.review;
    const form = document.createElement('form');
    form.className = 'flex flex-wrap items-end gap-2 py-1';
    const decision = document.createElement('select');
    decision.required = true;
    decision.setAttribute('aria-label', tr('claims.fineDecision'));
    decision.append(new Option(fineLabel(), ''), ...['approved', 'rejected', 'no_fine']
      .map(value => new Option(fineLabel(value), value)));
    decision.value = review.decision || '';
    const driver = document.createElement('select');
    driver.setAttribute('aria-label', tr('driver'));
    driver.append(new Option(tr('claims.selectFineDriver'), ''),
      ...review.drivers.map(person => new Option(person.name, person.key)));
    driver.value = review.driver_key || (review.drivers.length === 1 ? review.drivers[0].key : '');
    const amount = document.createElement('input');
    amount.type = 'number';
    amount.min = '0.01';
    amount.max = '9999999999.99';
    amount.step = '0.01';
    amount.inputMode = 'decimal';
    amount.placeholder = tr('claims.amount');
    amount.setAttribute('aria-label', tr('claims.amount'));
    amount.value = claim.amount_eur ?? '';
    const save = document.createElement('button');
    save.type = 'submit';
    save.className = 'journey-secondary';
    save.textContent = tr('claims.saveFineDecision');
    const status = document.createElement('span');
    status.setAttribute('role', 'status');
    status.className = 'basis-full text-sm';
    for (const control of [decision, driver, amount]) {
      control.className = 'max-w-full rounded-lg border border-slate-600 bg-slate-800 p-2 text-sm';
    }
    amount.classList.add('w-32');
    function updateFields() {
      const approved = decision.value === 'approved';
      amount.required = driver.required = approved;
      amount.hidden = driver.hidden = !approved;
      save.disabled = !decision.value || (approved && !review.drivers.length);
    }
    decision.addEventListener('change', updateFields);
    updateFields();
    form.append(decision, driver, amount, save, status);
    form.addEventListener('submit', async event => {
      event.preventDefault();
      if (save.disabled) return;
      const approved = decision.value === 'approved';
      const args = { p_journey_id: review.journey_id, p_event_key: review.event_key, p_decision: decision.value,
        p_driver_key: approved ? driver.value : null, p_amount_eur: approved ? amount.valueAsNumber : null,
        p_expected: review.reviewed_at };
      save.disabled = true;
      form.inert = true;
      try {
        await rpc('journey_set_accident_fine', args);
        void updateReviewBadges();
        if (activeJourney?.id === review.journey_id) await showClaims(activeJourney);
        if (reportFilters) await loadClaimReport(reportPage);
        status.textContent = tr('accounting.saved');
      } catch (error) {
        status.textContent = tr(error?.message === 'journey_edit_conflict' ? 'concurrentUpdate' : 'saveError');
      } finally {
        form.inert = false;
        updateFields();
      }
    });
    return form;
  }

  async function showClaims(journey) {
    const request = ++claimRequest;
    tripPanel.hidden = !canEditTrip(journey);
    claimList.replaceChildren();
    claimStatus.textContent = '';
    if (tripPanel.hidden) return;
    claimStatus.textContent = tr('loading');
    try {
      const claims = await claimRows({ p_journey_id: journey.id });
      if (request !== claimRequest) return;
      claimList.replaceChildren(...claims.map(claim => {
        const row = document.createElement('li');
        row.className = 'py-2';
        row.textContent = [claim.review && !claim.review.recorded_date ? '' : claim.claim_date,
          claim.review ? incidentReason(claim.review) : claim.reason,
          claim.amount_eur != null ? currency.format(claim.amount_eur) : ''].filter(Boolean).join(' · ');
        if (claim.review) row.append(fineReviewForm(claim));
        return row;
      }));
      claimStatus.textContent = claims.length ? '' : tr('claims.empty');
    } catch {
      if (request === claimRequest) claimStatus.textContent = tr('loadError');
    }
  }

  let activeJourney;
  claimForm.addEventListener('submit', async event => {
    event.preventDefault();
    const journey = activeJourney;
    if (!canEditTrip(journey)) return;
    const fields = claimForm.elements;
    const button = claimForm.querySelector('button');
    const draft = [journey.id, fields.day.value, fields.reason.value.trim(), fields.amount.valueAsNumber, fields.claimStatus.value || null];
    if (!draft[2]) return;
    const key = JSON.stringify(draft);
    if (claimDraft?.key !== key) claimDraft = { key, id: crypto.randomUUID() };
    button.disabled = true;
    try {
      await rpc('journey_add_claim_with_status', {
        p_id: claimDraft.id, p_journey_id: draft[0], p_date: draft[1], p_reason: draft[2], p_amount: draft[3], p_claim_status: draft[4]
      });
      if (activeJourney?.id === journey.id) {
        claimForm.reset();
        fields.day.value = today();
        await showClaims(journey);
      }
      claimDraft = undefined;
    } catch {
      if (activeJourney?.id === journey.id) claimStatus.textContent = tr('saveError');
    } finally {
      button.disabled = false;
    }
  });

  const reportPageSize = 25;
  let reportPage = 0, reportFilters, reportBusy = false;
  function readReportFilters() {
    const { from, to, status, driver, truck, fineDecision, reason } = reportForm.elements;
    if (from.value && to.value && from.value > to.value) {
      reportStatus.textContent = tr('claims.invalidDates');
      return null;
    }
    return { p_from: from.value || null, p_to: to.value || null, p_status: status.value || null,
      p_driver: driver.value, p_truck: truck.value, p_fine_decision: fineDecision.value || null, p_reason: reason.value };
  }
  const reportValues = row => [row.review && !row.review.recorded_date ? '' : row.claim_date, row.driver_name, row.truck_number,
    tr('reportApproval.' + row.report_status), row.review ? incidentReason(row.review) : row.reason,
    row.amount_eur == null ? '' : Number(row.amount_eur), row.review ? fineLabel(row.review.decision) : ''];

  async function loadClaimReport(page) {
    if (reportBusy || !reportFilters) return;
    reportBusy = true;
    reportPrevious.disabled = reportNext.disabled = true;
    reportStatus.textContent = tr('loading');
    try {
      const offset = page * reportPageSize;
      const { data: claims, error } = await claimQuery(reportFilters).range(offset, offset + reportPageSize);
      if (error) throw error;
      reportRows.replaceChildren(...claims.slice(0, reportPageSize).map(claim => {
        const row = document.createElement('tr');
        const values = reportValues(claim);
        if (values[5] !== '') values[5] = currency.format(values[5]);
        row.append(...values.map((value, index) => {
          const cell = document.createElement('td');
          cell.className = index === 5 ? 'p-3 text-right whitespace-nowrap' : 'p-3';
          if (index === 1) cell.append(driverNameLink(value, incidentYear(claim.claim_date)));
          else if (index === 6 && claim.review) cell.append(fineReviewForm(claim));
          else cell.textContent = value ?? '';
          return cell;
        }));
        return row;
      }));
      reportPage = page;
      reportResults.hidden = !claims.length && page === 0;
      reportStatus.textContent = claims.length ? '' : tr('claims.empty');
      reportPageLabel.textContent = tr('claims.page').replace('{page}', page + 1);
      reportPrevious.disabled = page === 0;
      reportNext.disabled = claims.length <= reportPageSize;
    } catch {
      reportStatus.textContent = tr('loadError');
      reportPrevious.disabled = reportPage === 0;
    } finally {
      reportBusy = false;
    }
  }

  reportPrevious.addEventListener('click', () => void loadClaimReport(reportPage - 1));
  reportNext.addEventListener('click', () => void loadClaimReport(reportPage + 1));
  reportForm.addEventListener('submit', async event => {
    event.preventDefault();
    if (reportBusy) return;
    const filters = readReportFilters();
    if (!filters) return;
    if (event.submitter !== reportExport) {
      reportFilters = filters;
      reportResults.hidden = true;
      await loadClaimReport(0);
      return;
    }
    reportExport.disabled = true;
    reportBusy = true;
    reportStatus.textContent = tr('loading');
    try {
      const claims = await claimRows(filters);
      reportStatus.textContent = claims.length ? tr('claims.exported').replace('{count}', claims.length) : tr('claims.empty');
      if (claims.length) downloadTableCsv([
        [tr('claims.date'), tr('driver'), tr('truck'), tr('claims.reportStatus'), tr('claims.reason'), tr('claims.amount'), tr('claims.fineDecision')],
        ...claims.map(reportValues)
      ], 'pretenzijos.csv');
    } catch {
      reportStatus.textContent = tr('loadError');
    } finally {
      reportExport.disabled = false;
      reportBusy = false;
    }
  });

  return journey => {
    if (activeJourney?.id !== journey?.id) {
      claimForm.reset();
      claimForm.elements.day.value = today();
    }
    activeJourney = journey;
    void showClaims(journey);
  };
}
