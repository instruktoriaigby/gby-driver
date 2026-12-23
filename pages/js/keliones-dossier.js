import { driverWarningHtml, driverWarningMarkers } from './keliones-incident-warnings.js';

const letterheadLogo = new URL('../../assets/gby-letterhead-logo.png', import.meta.url).href;
const letterheadFooter = new URL('../../assets/gby-letterhead-footer.png', import.meta.url).href;

function escapeHtml(text) {
  return String(text).replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;').replaceAll("'", '&#39;');
}

function dossierDocument({ heading, time, rows, sections, counts }, locale, tr) {
  return `<!doctype html>
    <html lang="${escapeHtml(locale)}"><head><meta charset="utf-8">
      <title>${escapeHtml(heading)}</title>
      <style>
        @page { size: A4 portrait; margin: 0; }
        * { box-sizing: border-box; }
        body { margin: 0; font: 10pt Arial, sans-serif; color: #172033; }
        .logo, .letterhead-footer { display: block; position: absolute; height: auto; }
        .logo { top: 8mm; right: 20.7mm; width: 49.56mm; }
        .letterhead-footer { bottom: 4.2mm; left: 9.5mm; width: 191.2mm; }
        h1 { margin: 0 0 3mm; font-size: 19pt; overflow-wrap: anywhere; }
        p { margin: 0 0 4mm; line-height: 1.4; }
        table { width: 100%; border-collapse: collapse; }
        th, td { padding: 2mm; border-bottom: 1px solid #cbd5e1; text-align: left; vertical-align: top; overflow-wrap: anywhere; }
        th { width: 56%; font-weight: normal; }
        tr { break-inside: avoid; }
        .section-heading { break-after: avoid; }
        .section-heading h2 { margin: 1.5mm 0 0; font-size: 13pt; }
        .section-heading td, .event-row th, .event-row td { padding: 1.5mm 2mm; }
        .event-detail { white-space: pre-wrap; }
        .event-fields { margin: 0; }
        .event-fields div { display: grid; grid-template-columns: 35mm 1fr; gap: 2mm; margin-top: 1mm; }
        .event-fields dt { color: #475569; }
        .event-fields dd { margin: 0; white-space: pre-wrap; }
        .event-date { display: inline-block; margin-bottom: 0.5mm; font-weight: bold; }
        .introduction { padding: 0; border: 0; }
        .page-top, .page-bottom { display: none; }
        @media screen {
          html { background: #e2e8f0; }
          body { position: relative; width: 210mm; min-height: 297mm; margin: 12px auto; padding: 34mm 16mm 32mm; background: white; }
        }
        @media print {
          .logo, .letterhead-footer { position: fixed; }
          main { width: 178mm; margin: 0 auto; }
          .page-top { display: table-header-group; }
          .page-bottom { display: table-footer-group; }
          .page-top td, .page-bottom td { padding: 0; border: 0; }
          .page-top td { height: 34mm; }
          .page-bottom td { height: 32mm; }
        }
      </style>
    </head><body>
      <header><img class="logo" src="${escapeHtml(letterheadLogo)}" alt="GBY"></header>
      <footer><img class="letterhead-footer" src="${escapeHtml(letterheadFooter)}" alt="UAB „GBY“ · www.gby.lt"></footer>
      <div class="sheet">
      <main>
        <table>
          <thead class="page-top" aria-hidden="true"><tr><td colspan="2"></td></tr></thead>
          <tbody>
            <tr><td class="introduction" colspan="2">
              <h1>${escapeHtml(heading)}${driverWarningHtml(counts, tr)}</h1>
              <p>${escapeHtml(time)}</p>
            </td></tr>
            ${rows.map(([key, value]) => `<tr><th scope="row">${escapeHtml(key)}</th><td>${escapeHtml(value)}</td></tr>`).join('')}
            ${sections.map(({ title, entries, emptyText }) => `
              <tr class="section-heading"><td colspan="2"><h2>${escapeHtml(title)}</h2></td></tr>
              ${entries.length ? entries.map(([date, details, warnings]) =>
                Array.isArray(details)
                  ? `<tr class="event-row"><td colspan="2"><span class="event-date">${escapeHtml(date)}${warnings ? driverWarningHtml(warnings, tr) : ''}</span>
                      <dl class="event-fields">${details.map(([label, value]) =>
                        `<div><dt>${escapeHtml(label)}</dt><dd>${escapeHtml(value)}</dd></div>`).join('')}</dl></td></tr>`
                  : `<tr class="event-row"><th scope="row">${escapeHtml(date)}</th><td class="event-detail">${escapeHtml(details)}</td></tr>`).join('')
                : `<tr class="event-row"><td colspan="2">${escapeHtml(emptyText ?? tr('dossier.none'))}</td></tr>`}
            `).join('')}
          </tbody>
          <tfoot class="page-bottom" aria-hidden="true"><tr><td colspan="2"></td></tr></tfoot>
        </table>
      </main>
      </div>
    </body></html>`;
}

const incidentKinds = {
  fuel_theft_count: 'fuel_theft',
  traffic_accident_count: 'traffic_accident',
  cargo_defect_count: 'cargo_damage'
};

export function initDriverDossier({ find, tr, t, rpc, number, km, locale, incidentFields, incidentInputs, driverNameLink, dossierModes, refreshWarnings }) {
  const dialog = find('DriverDossier');
  const title = find('DossierTitle');
  const period = find('DossierPeriod');
  const status = find('DossierStatus');
  const fleetOptions = find('DossierFleetOptions');
  const conductPanel = find('DossierConduct');
  const conductForm = conductPanel.querySelector('form');
  const conductNotice = conductForm.querySelector('[data-conduct-status]');
  const conductDate = conductForm.elements.occurredOn;
  const saveConduct = conductForm.querySelector('[value="save"]');
  const removeConduct = conductForm.querySelector('[value="remove"]');
  let conductTarget, editingMisconduct, misconductRequestId;
  const metrics = find('DossierMetrics');
  const events = find('DossierEvents');
  const pdf = find('DossierPdf');
  const annual = find('IncidentYearTotals');
  const annualPanel = find('AnnualIncidents');
  const annualName = find('AnnualIncidentName');
  const annualLabel = find('AnnualIncidentLabel');
  const annualRows = find('AnnualIncidentRows');
  const manualDetails = find('ManualIncidentDetails');
  const manualTemplate = find('ManualIncidentTemplate');
  const manualLists = new Map();
  const saveIncidents = find('Incidents').querySelector('[type=submit]');
  const date = new Intl.DateTimeFormat(locale, { dateStyle: 'medium', timeZone: 'UTC' });
  const month = new Intl.DateTimeFormat(locale, { month: 'long', year: 'numeric', timeZone: 'UTC' });
  let preview, request = 0, dialogRequest = 0, report, opener;
  let summaryId, summaryRequest;
  const dateOnly = value => value ? date.format(new Date(value + 'T00:00:00Z')) : '—';
  const amount = (value, currency) => value == null ? '—' :
    new Intl.NumberFormat(locale, { style: 'currency', currency }).format(value);
  const quantity = value => value == null ? '—' : number.format(value);
  const rate = value => value == null ? '—' : quantity(value) + ' l/100 km';
  const incidentLabel = name => tr('summaryFields.' + name[0].toLowerCase() + name.slice(1));
  const totalsLabel = (year, totals) => tr('dossier.yearTotals').replace('{year}', year) + ' · ' + totals.join(' · ');
  const kindLabels = new Map();

  for (const [column, label] of incidentFields) {
    const kind = incidentKinds[column];
    kindLabels.set(kind, incidentLabel(label));
    const section = document.createElement('section');
    section.className = 'space-y-2';
    const heading = document.createElement('h3');
    heading.className = 'text-sm font-semibold';
    heading.textContent = incidentLabel(label);
    const list = document.createElement('div');
    list.className = 'space-y-2';
    const add = document.createElement('button');
    add.type = 'button';
    add.className = 'journey-secondary';
    add.textContent = tr('incidentHistory.addDetails');
    add.addEventListener('click', () => appendManualDetails(kind).focus());
    manualLists.set(kind, list);
    section.append(heading, list, add);
    manualDetails.append(section);
  }

  function appendManualDetails(kind, values = {}) {
    const fields = manualTemplate.content.firstElementChild.cloneNode(true);
    fields.querySelector('legend').textContent = kindLabels.get(kind);
    if (kind !== 'cargo_damage') fields.querySelector('[data-cargo-defect-client]').remove();
    const inputs = fields.querySelectorAll('[data-incident-detail]');
    for (const input of inputs) {
      input.value = values[input.dataset.incidentDetail] ?? '';
      input.previousElementSibling.textContent = tr('incidentHistory.' + input.dataset.incidentDetail);
    }
    const remove = fields.querySelector('[data-remove-incident]');
    remove.textContent = tr('incidentHistory.removeDetails');
    remove.addEventListener('click', () => fields.remove());
    manualLists.get(kind).append(fields);
    return inputs[0];
  }

  function showAnnual(data, journey) {
    annualName.replaceChildren(driverNameLink(data.driver_name, data.year, undefined, {
      journeyId: journey.id, counts: data, dossierYear: data.year
    }));
    annualLabel.textContent = ' · ' + totalsLabel(data.year, incidentFields.map(([column, label]) =>
      incidentLabel(label) + ' – ' + quantity(data[column])
    ));
    const entries = data.events.map(event => {
      const row = document.createElement('li');
      const header = document.createElement('p');
      header.className = 'font-medium';
      header.textContent = [
        dateOnly(event.occurred_on) + (event.recorded_date ? '' : ' (' + tr('incidentHistory.tripDate') + ')'),
        kindLabels.get(event.kind) + (event.quantity > 1 ? ' × ' + quantity(event.quantity) : '')
      ].join(' · ');
      const detail = document.createElement('p');
      detail.className = 'break-words whitespace-pre-wrap text-slate-300';
      detail.textContent = [
        tr('incidentHistory.indicator') + ' – ' + (event.indicator || '—'),
        tr('incidentHistory.comment') + ' – ' + (event.comment || '—')
      ].join(' · ');
      row.append(header, detail);
      return row;
    });
    if (!entries.length) {
      const empty = document.createElement('li');
      empty.textContent = tr('incidentHistory.empty');
      entries.push(empty);
    }
    annualRows.replaceChildren(...entries);
  }

  function loadSummary(journey) {
    if (summaryId !== journey?.id) annualPanel.open = false;
    summaryId = journey?.id;
    annualName.textContent = '';
    annualRows.replaceChildren();
    annualLabel.textContent = journey ? tr('loading') : '';
    if (!journey) {
      summaryRequest = undefined;
      return;
    }
    const pending = rpc('journey_annual_incidents', { p_id: journey.id });
    summaryRequest = pending;
    pending.then(data => {
      if (summaryRequest === pending) showAnnual(data, journey);
    }).catch(() => {
      if (summaryRequest === pending) annualLabel.textContent = tr('dossier.loadError');
    });
  }

  function updatePreview() {
    if (!preview) return;
    const { data, journey } = preview;
    const totals = incidentFields.map(([column, label]) => {
      const field = incidentInputs[column];
      const change = data.trip_in_year && field.validity.valid && Number.isInteger(field.valueAsNumber)
        ? field.valueAsNumber - (journey[column] ?? 0) : 0;
      return incidentLabel(label) + ' – ' + number.format(Number(data[column]) + change);
    });
    annual.textContent = totalsLabel(data.year, totals);
  }

  async function loadPreview(journey) {
    const version = ++request;
    preview = undefined;
    annual.textContent = tr('loading');
    saveIncidents.disabled = true;
    manualDetails.inert = true;
    for (const list of manualLists.values()) list.replaceChildren();
    try {
      const data = await summaryRequest;
      if (version !== request || !data?.manual_details) return;
      preview = { data, journey };
      for (const [kind, entries] of Object.entries(data.manual_details)) {
        for (const entry of entries) appendManualDetails(kind, entry);
      }
      saveIncidents.disabled = false;
      manualDetails.inert = false;
      updatePreview();
    } catch {
      if (version === request) annual.textContent = tr('dossier.loadError');
    }
  }

  function clearPreview() {
    request++;
    preview = undefined;
    annual.textContent = '';
  }

  function manualChanges() {
    if (!preview) return;
    const details = Object.fromEntries([...manualLists].map(([kind, list]) => [
      kind, [...list.children].map(fields => Object.fromEntries(
        [...fields.querySelectorAll('[data-incident-detail]')].filter(input => input.value.trim()).map(input => [
          input.dataset.incidentDetail, input.value.trim()
        ])
      ))
    ]));
    return { p_details: details, p_expected_details: preview.data.manual_details };
  }

  function reportRows(data) {
    const mileageRows = [[tr('dossier.distance'), data.distance_km == null ? '—' : km(data.distance_km)]];
    for (const unit of ['week', 'month']) {
      const average = data.average_mileage?.[unit];
      if (average > 0) mileageRows.push([tr('dossier.mileage.' + unit), km(average)]);
    }
    return [
      [tr('dossier.firstJourney'), dateOnly(data.first_journey)],
      [tr('dossier.hiredOn'), dateOnly(data.hired_on)],
      ...(Array.isArray(data.journey_history) ? [[tr('dossier.totalJourneys'), quantity(data.journey_history.length)]] : []),
      [tr('dossier.companyDays'), quantity(data.company_days)],
      [tr('dossier.offTripPercent'), data.off_trip_percent == null ? '—' : number.format(data.off_trip_percent) + ' %'],
      [tr('dossier.workDays'), quantity(data.work_days)],
      [tr('dossier.crewDays'), quantity(data.crew_days)],
      ...mileageRows,
      ...incidentFields.map(([column, label]) => [incidentLabel(label), quantity(data[column])]),
      [tr('dossier.lastEco'), quantity(data.eco_score)],
      [tr('dossier.recentEco'), quantity(data.eco_average)],
      ...('trip_rating_average' in data ? [[tr('dossier.recentTripRating'), quantity(data.trip_rating_average)]] : []),
      [tr('dossier.boardFuel'), rate(data.board_fuel_rate)],
      ...(data.staff_view === false ? [] : [[tr('dossier.claims'), data.claims.count
        ? amount(data.claims.amount, 'EUR') + ' (' + number.format(data.claims.count) + ')' : tr('dossier.none')]])
    ];
  }

  function reportEvents(data) {
    const incidents = data.incident_entries ?? [];
    const systemDefects = incidents.filter(event => event.kind === 'cargo_damage');
    const pastDefects = data.past_cargo_defect_entries ?? [];
    const registeredDefects = data.driver_defects ?? [];
    const claims = data.claim_entries ?? [];
    const misconduct = data.misconduct_entries ?? [];
    const journeyHistory = data.journey_history;
    const hasTripRatings = Array.isArray(journeyHistory) && 'trip_rating_average' in data;
    const tripRating = journey => journey.score == null ? tr('dossier.ratingPending')
      : tr('dossier.tripRating').replace('{score}', quantity(journey.score));
    const monthlyFleetPlace = journey => {
      if (journey.fleet_place == null || !(journey.ranked_count > 0)) return '';
      const key = journey.ranked_count === 1 ? 'onlyRankedDriver'
        : journey.tied_count > 1 ? 'sharedMonthlyFleetPlace' : 'monthlyFleetPlace';
      return tr('dossier.' + key)
        .replace('{place}', quantity(journey.fleet_place))
        .replace('{count}', quantity(journey.ranked_count));
    };
    const dates = event => dateOnly(event.occurred_on)
      + (event.recorded_date === false ? ' (' + tr('incidentHistory.tripDate') + ')' : '');
    const locationDetails = event => {
      const locationKey = 'app.loc_' + event.defect_location;
      const location = event.defect_location && t?.(locationKey);
      return [
        [tr('dossier.loadingPlace'), event.loading_place],
        [tr('dossier.unloadingPlace'), event.unloading_place],
        [tr('dossier.damageLocation'), location && location !== locationKey ? location : event.defect_location]
      ];
    };
    const incidentLine = (event, descriptionKey) => [
      dates(event),
      [
        [tr(descriptionKey), event.comment || tr('dossier.sourceDescriptionMissing')],
        [tr('incidentHistory.client'), event.client],
        [tr('dossier.quantity'), event.quantity > 1 && quantity(event.quantity)],
        [tr('incidentHistory.indicator'), event.indicator !== event.claim_status && event.indicator],
        ...locationDetails(event),
        [tr('incidentImport.id'), event.source_id]
      ].filter(([, value]) => value)
    ];
    const statuses = [['I', 'claimPreliminary'], ['G', 'claimClosed'], ['G/A', 'claimPartiallyClosed'], [null, 'noClaimStatus']];
    return [
      ...(data.conduct?.active && !misconduct.some(entry => entry.fraud && entry.comment === data.conduct.comment) ? [{
        title: tr('incidentHistory.conductWarning'),
        entries: [['', [[tr('dossier.instructorComment'), data.conduct.comment]]]]
      }] : []),
      ...(misconduct.length ? [{
        title: tr('dossier.misconduct'),
        entries: misconduct.map(entry => [
          dateOnly(entry.occurred_on),
          [[tr('dossier.instructorComment'), entry.comment]],
          { misconduct_count: 1, misconduct_fraud_count: entry.fraud ? 1 : 0 },
          entry
        ])
      }] : []),
      ...('active_tasks' in data ? [{
        title: tr('dossier.activeTasks'),
        emptyText: tr(data.active_tasks === null ? 'dossier.taskAccountUnavailable' : 'dossier.noActiveTasks'),
        entries: (data.active_tasks ?? []).map(task => [
          task.title,
          [
            [tr('dossier.taskCreatedOn'), dateOnly(task.created_on)],
            ...(task.awaiting_approval ? [[tr('dossier.taskStatus'), tr('dossier.taskAwaitingApproval')]] : [])
          ]
        ])
      }] : []),
      hasTripRatings ? {
        title: tr('dossier.ratingsByClosingMonth'),
        entries: journeyHistory.filter(journey => journey.ended_on)
          .sort((a, b) => b.ended_on.localeCompare(a.ended_on))
          .map(journey => [
            month.format(new Date(journey.ended_on + 'T00:00:00Z')),
            [
              dateOnly(journey.ended_on), journey.truck_number, tripRating(journey),
              journey.mode && tr('fleetNames.' + journey.mode), monthlyFleetPlace(journey)
            ].filter(Boolean).join(' · ')
          ])
      } : {
        title: tr('dossier.ratingHistory'),
        entries: (data.rating_history ?? []).map(rating => [
          month.format(new Date(rating.month + 'T00:00:00Z')),
          [
            tr('fleetNames.' + rating.mode),
            rating.score == null ? tr('dossier.ratingPending') : tr('dossier.ratingResult')
              .replace('{score}', quantity(rating.score)).replace('{place}', quantity(rating.place)),
            rating.score != null && (!rating.month_closed || rating.partial) && tr('dossier.provisionalRating')
          ].filter(Boolean).join(' · ')
        ])
      },
      {
        title: tr('toyotaAudits.title'),
        entries: (data.toyota_entries ?? []).map(event => [
          dates(event) + ' · ' + tr('toyotaAudits.' + event.kind),
          [[tr('truck'), event.plate], [tr('incidentHistory.comment'), [event.place, event.comment].filter(Boolean).join(' · ')]]
            .filter(([, value]) => value)
        ])
      },
      {
        title: tr('summaryFields.trafficAccidents'),
        entries: incidents.filter(event => event.kind === 'traffic_accident')
          .map(event => incidentLine(event, 'dossier.circumstances'))
      },
      {
        title: tr('dossier.registeredDefects').replace('{count}', quantity(registeredDefects.length)),
        entries: registeredDefects.map(event => [
          dates(event),
          [
            [tr('dossier.stage'), tr('dossier.defectStage.' + event.stage)],
            ...locationDetails(event),
            [tr('incidentHistory.comment'), event.comment]
          ].filter(([, value]) => value)
        ])
      },
      ...statuses.map(([status, key]) => {
        const parts = systemDefects.filter(event => (event.claim_status ?? null) === status);
        const filedClaims = claims.filter(claim => (claim.claim_status ?? null) === status);
        return {
          title: tr('dossier.' + key).replace('{count}', quantity(parts.reduce((sum, event) =>
            sum + Number(event.quantity ?? 1), filedClaims.length))),
          entries: [
            ...parts.map(event => [event.occurred_on, incidentLine(event, 'dossier.damageDescription')]),
            ...filedClaims.map(claim => [claim.occurred_on, [
              dates(claim), [tr('claims.title'), amount(claim.amount_eur, 'EUR'), claim.reason].filter(Boolean).join(' · ')
            ]])
          ].sort(([a], [b]) => b.localeCompare(a)).map(([, line]) => line)
        };
      }),
      {
        title: tr('claims.finesInClaims'),
        entries: [
          ...(data.accident_fine_reviews ?? []).map(review => [
            dates(review), [tr('claims.accident'), review.source_id, tr('claims.fine.' + (review.decision || 'pending')),
              review.amount_eur == null ? '' : amount(review.amount_eur, 'EUR')].filter(Boolean).join(' · ')
          ]),
          ...(data.fine_entries ?? []).map(fine => [
            dateOnly(fine.occurred_on), [amount(fine.amount, fine.currency), fine.description].filter(Boolean).join(' · ')
          ])
        ]
      },
      ...(pastDefects.length ? [{
        title: tr('dossier.pastCargoDefects'),
        entries: pastDefects.map(event => incidentLine(event, 'dossier.damageDescription'))
      }] : [])
    ];
  }

  function renderEventSection({ title, entries, emptyText }) {
    const section = document.createElement('section');
    const heading = document.createElement('h3');
    heading.className = 'font-semibold';
    heading.textContent = title;
    section.append(heading);
    if (!entries.length) {
      const empty = document.createElement('p');
      empty.className = 'text-sm text-slate-300';
      empty.textContent = emptyText ?? tr('dossier.none');
      section.append(empty);
      return section;
    }
    const list = document.createElement('ul');
    list.className = 'divide-y divide-slate-700 text-sm';
    for (const [date, details, warnings, misconduct] of entries) {
      const item = document.createElement('li');
      item.className = 'py-1 whitespace-pre-wrap break-words';
      if (Array.isArray(details)) {
        const heading = document.createElement('p');
        heading.className = 'font-medium';
        heading.textContent = date;
        if (warnings) heading.append(...driverWarningMarkers(warnings, tr));
        const fields = document.createElement('dl');
        fields.className = 'grid gap-x-3 gap-y-1 py-1 sm:grid-cols-[minmax(8rem,auto)_1fr]';
        for (const [label, value] of details) {
          const term = document.createElement('dt');
          term.className = 'text-slate-400';
          term.textContent = label;
          const detail = document.createElement('dd');
          detail.textContent = value;
          fields.append(term, detail);
        }
        item.append(heading, fields);
        if (misconduct?.id && conductTarget) {
          const editEntry = document.createElement('button');
          editEntry.type = 'button';
          editEntry.className = 'journey-secondary';
          editEntry.textContent = tr('dossier.editMisconduct');
          editEntry.addEventListener('click', () => {
            conductPanel.open = true;
            conductDate.value = misconduct.occurred_on;
            loadMisconductDate(misconduct.id);
            conductForm.elements.comment.focus();
          });
          item.append(editEntry);
        }
      } else {
        item.textContent = date + ' · ' + details;
      }
      list.append(item);
    }
    section.append(list);
    return section;
  }

  function loadMisconductDate(entryId) {
    editingMisconduct = conductTarget?.data.misconduct_entries?.find(entry =>
      entry.occurred_on === conductDate.value && (!entryId || entry.id === entryId));
    misconductRequestId = undefined;
    conductForm.elements.comment.value = editingMisconduct?.comment ?? '';
    conductForm.elements.fraud.checked = editingMisconduct?.fraud === true;
    saveConduct.textContent = tr(editingMisconduct ? 'dossier.updateMisconduct' : 'dossier.saveMisconduct');
    removeConduct.hidden = !editingMisconduct?.id;
    conductNotice.textContent = '';
  }

  function showDossier(data, query) {
    const { mode } = query;
    const heading = tr('dossier.title') + ' – ' + data.driver_name;
    const time = [tr('dossier.period').replace('{year}', data.year).replace('{end}', dateOnly(data.as_of)),
      mode && tr('fleetNames.' + mode)].filter(Boolean).join(' · ');
    const rows = reportRows(data);
    const sections = reportEvents(data);
    const misconduct = data.misconduct_entries ?? [];
    const counts = { ...data, misconduct_count: misconduct.length,
      misconduct_fraud_count: misconduct.filter(entry => entry.fraud).length };
    report = { heading, time, rows, sections, counts };
    conductTarget = data.conduct_driver_id || data.misconduct_historical_key ? { data, query } : undefined;
    conductPanel.hidden = !conductTarget;
    conductForm.reset();
    conductDate.min = data.year + '-01-01';
    conductDate.max = data.as_of;
    conductDate.value = data.as_of;
    conductForm.querySelector('[value="clear"]').hidden = !data.conduct?.active || Boolean(data.conduct.entry_id);
    loadMisconductDate();
    title.replaceChildren(heading, ...driverWarningMarkers(counts, tr));
    period.textContent = time;
    status.textContent = '';
    fleetOptions.hidden = true;
    fleetOptions.replaceChildren();
    metrics.replaceChildren(...rows.map(([label, value]) => {
      const row = document.createElement('div');
      row.className = 'rounded-lg bg-slate-800 p-3';
      const key = document.createElement('dt');
      key.className = 'text-sm text-slate-300';
      key.textContent = label;
      const result = document.createElement('dd');
      result.className = 'font-semibold';
      result.textContent = value;
      row.append(key, result);
      return row;
    }));
    events.replaceChildren(...sections.map(renderEventSection));
    pdf.disabled = false;
  }

  async function open({ name = null, year = null, driverId = null, journeyId = null, secondary = false, mode = null }, trigger) {
    const query = { name, year, driverId, journeyId, secondary, mode };
    const version = ++dialogRequest;
    report = undefined;
    opener = trigger;
    title.textContent = [tr('dossier.title'), name].filter(Boolean).join(' – ');
    period.textContent = '';
    fleetOptions.hidden = true;
    fleetOptions.replaceChildren();
    metrics.replaceChildren();
    events.replaceChildren();
    status.textContent = tr('loading');
    conductPanel.hidden = true;
    conductPanel.open = false;
    conductTarget = undefined;
    pdf.disabled = true;
    if (!dialog.open) dialog.showModal();
    const current = () => version === dialogRequest && dialog.open;
    const load = fleet => rpc('journey_driver_dossier_report', {
      p_journey_id: journeyId, p_driver_id: driverId, p_driver_name: name,
      p_secondary: secondary, p_year: year, p_mode: fleet
    });
    try {
      const data = await load(mode);
      if (current()) showDossier(data, query);
    } catch (error) {
      if (!current()) return;
      const unavailable = error?.message === 'journey_dossier_driver_unavailable';
      if (unavailable && !journeyId && !driverId && !mode && name && dossierModes.length > 1) {
        const results = await Promise.allSettled(dossierModes.map(async fleet => ({ fleet, data: await load(fleet) })));
        if (!current()) return;
        const choices = results.filter(result => result.status === 'fulfilled').map(result => result.value);
        if (choices.length) {
          fleetOptions.replaceChildren(...choices.map(({ fleet, data }) => {
            const button = document.createElement('button');
            button.type = 'button';
            button.className = 'journey-secondary';
            const count = data.journey_history?.length;
            button.textContent = tr('fleetNames.' + fleet) + (count == null ? '' :
              ' · ' + tr('dossier.fleetJourneyCount').replace('{count}', quantity(count)));
            button.addEventListener('click', () => {
              if (!current()) return;
              showDossier(data, { ...query, mode: fleet });
              pdf.focus();
            });
            return button;
          }));
          status.textContent = tr('dossier.chooseFleet');
          fleetOptions.hidden = false;
          fleetOptions.firstElementChild.focus();
          return;
        }
      }
      status.textContent = tr(unavailable ? 'dossier.driverUnavailable' : 'dossier.loadError');
    }
  }

  conductDate.addEventListener('input', () => loadMisconductDate());
  conductForm.addEventListener('input', () => { misconductRequestId = undefined; });
  conductForm.addEventListener('submit', async event => {
    event.preventDefault();
    const target = conductTarget;
    if (!target || conductForm.inert) return;
    const { data, query } = target;
    const clear = event.submitter?.value === 'clear';
    const remove = event.submitter?.value === 'remove';
    const selectedDay = conductDate.value;
    const comment = conductForm.elements.comment.value.trim();
    if (!clear && editingMisconduct && editingMisconduct.occurred_on !== selectedDay) {
      loadMisconductDate();
      return;
    }
    if (remove && (!editingMisconduct?.id || editingMisconduct.occurred_on !== selectedDay)) return;
    if (!clear && !remove && !comment) {
      conductNotice.textContent = tr('dossier.instructorComment');
      conductForm.elements.comment.focus();
      return;
    }
    conductForm.inert = true;
    try {
      if (clear) {
        await rpc('journey_set_driver_conduct', {
          p_driver_id: data.conduct_driver_id, p_active: false, p_comment: null, p_expected: data.conduct?.changed_at ?? null
        });
      } else {
        await rpc('journey_update_misconduct', {
          p_id: editingMisconduct?.id ?? (misconductRequestId ??= crypto.randomUUID()),
          p_expected: editingMisconduct?.version ?? null,
          p_driver_id: data.conduct_driver_id ?? null, p_historical_key: data.misconduct_historical_key ?? null,
          p_journey_id: query.journeyId, p_driver_name: query.name, p_secondary: query.secondary,
          p_year: data.year, p_mode: query.mode, p_occurred_on: selectedDay,
          p_comment: comment, p_fraud: conductForm.elements.fraud.checked, p_remove: remove
        });
      }
      refreshWarnings();
      if (conductTarget === target && dialog.open) {
        const reload = open({ ...query, year: data.year }, opener);
        const version = dialogRequest;
        await reload;
        if (version === dialogRequest && dialog.open && conductTarget) {
          conductPanel.open = true;
          conductDate.value = selectedDay;
          loadMisconductDate();
          conductNotice.textContent = tr(clear ? 'dossier.fraudCleared' : remove ? 'dossier.misconductRemoved' : 'dossier.misconductSaved');
        }
      }
    } catch (error) {
      if (conductTarget === target) {
        conductNotice.textContent = tr(error?.message === 'journey_edit_conflict' ? 'concurrentUpdate' : 'saveError');
      }
    } finally {
      conductForm.inert = false;
    }
  });

  dialog.addEventListener('close', () => {
    dialogRequest++;
    report = undefined;
    if (opener?.isConnected) opener.focus();
    opener = undefined;
  });
  pdf.addEventListener('click', async () => {
    if (!report) return;
    const activeReport = report;
    pdf.disabled = true;
    status.textContent = '';
    const frame = document.createElement('iframe');
    frame.title = activeReport.heading;
    frame.setAttribute('aria-hidden', 'true');
    frame.tabIndex = -1;
    frame.style.cssText = 'position:fixed;width:1px;height:1px;left:-10000px;border:0';
    const loaded = new Promise(resolve => frame.addEventListener('load', resolve, { once: true }));
    frame.srcdoc = dossierDocument(activeReport, locale, tr);
    document.body.append(frame);
    const previousPageTitle = document.title;
    const restorePageTitle = () => {
      if (document.title === activeReport.heading) document.title = previousPageTitle;
    };
    let printing = false;
    try {
      await loaded;
      if (report !== activeReport) return;
      await Promise.all(Array.from(frame.contentDocument.images, image => image.decode()));
      if (report !== activeReport) return;
      const preview = frame.contentWindow;
      preview.addEventListener('afterprint', () => {
        restorePageTitle();
        frame.remove();
      }, { once: true });
      preview.focus();
      document.title = activeReport.heading;
      preview.print();
      printing = true;
    } catch {
      if (report === activeReport) status.textContent = tr('dossier.printError');
    } finally {
      if (!printing) {
        restorePageTitle();
        frame.remove();
      }
      if (report === activeReport) pdf.disabled = false;
    }
  });
  return { loadSummary, loadPreview, updatePreview, clearPreview, manualChanges, open, isOpen: () => dialog.open };
}
