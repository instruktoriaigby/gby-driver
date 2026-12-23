import { vilniusCalendarDay } from './keliones-metrics.js';
import { readJourneyOrderFile } from './keliones-order-file.js?v=179';

const pageSize = 25;
const batchSize = 2000;
const firstPersonalRatingMonth = '2026-10';
const fileErrors = ['fileTooLarge', 'invalidHeaders', 'invalidFile', 'emptyFile'];

export function initJourneyRating({ panel, tr, rpc, isAdmin, personal, defaultFleet, driverNameLink }) {
  const filters = panel.querySelector('[data-rating-filters]');
  const month = filters.elements.month;
  const fleet = filters.elements.fleet;
  const driverSearch = filters.elements.driver_search;
  const status = panel.querySelector('[data-rating-status]');
  const personalDetails = panel.querySelector('[data-rating-personal-details]');
  const method = panel.querySelector('[data-rating-method]');
  const winner = panel.querySelector('[data-rating-winner]');
  const results = panel.querySelector('[data-rating-results]');
  const body = panel.querySelector('[data-rating-rows]');
  const benchmarks = panel.querySelector('[data-rating-benchmarks]');
  const benchmarkRows = panel.querySelector('[data-rating-benchmark-rows]');
  const previous = panel.querySelector('[data-rating-prev]');
  const next = panel.querySelector('[data-rating-next]');
  const pageLabel = panel.querySelector('[data-rating-page]');
  const label = (key, values = {}) => tr('rating.' + key)
    .replace(/\{(\w+)\}/g, (found, name) => values[name] ?? found);
  const format = value => value == null ? '—'
    : new Intl.NumberFormat(document.documentElement.lang || 'lt', { maximumFractionDigits: 2 }).format(value);
  let page = 0;
  let request = 0;
  let scope;

  const lastMonth = new Date(vilniusCalendarDay(Date.now()) * 86400000);
  lastMonth.setUTCDate(1);
  lastMonth.setUTCMonth(lastMonth.getUTCMonth() - 1);
  if (personal) month.min = firstPersonalRatingMonth;
  month.value = lastMonth.toISOString().slice(0, 7);
  if (personal && month.value < month.min) month.value = month.min;
  if (personal) {
    const registeredFleet = panel.querySelector('[data-rating-registered-fleet-name]');
    registeredFleet.textContent = tr('fleetNames.' + defaultFleet);
    registeredFleet.dataset.i18n = 'trip.fleetNames.' + defaultFleet;
    panel.querySelector('[data-rating-registered-fleet]').hidden = false;
    panel.querySelector('[data-rating-fleet-choice]').hidden = true;
    fleet.disabled = true;
  } else if (defaultFleet) {
    fleet.value = defaultFleet;
    fleet.disabled = true;
  }
  panel.querySelector('[data-rating-staff-title]').hidden = personal;
  panel.querySelector('[data-rating-personal-title]').hidden = !personal;
  panel.querySelector('[data-rating-driver-search]').hidden = personal;
  driverSearch.disabled = personal;
  method.hidden = personal;
  panel.hidden = false;

  function tripsCell(trips) {
    const details = document.createElement('details');
    const toggle = document.createElement('summary');
    toggle.textContent = format(trips.length);
    toggle.className = 'cursor-pointer';
    toggle.setAttribute('aria-label', label('trips') + ' ' + toggle.textContent);
    details.append(toggle);
    for (const trip of trips) {
      const form = document.createElement('form');
      form.className = 'journey-field my-2 min-w-48';
      const title = document.createElement('p');
      title.textContent = `${trip.truck_number} · ${trip.first_day} – ${trip.last_day}`;
      if (trip.covered_days > 0) title.textContent += ` · ${label('tripOrders', { count: format(trip.orders) })}`;
      const score = document.createElement('p');
      score.textContent = label('tripScore', { score: format(trip.score) });
      const field = document.createElement('label');
      const input = document.createElement('input');
      input.type = 'number';
      input.inputMode = 'numeric';
      input.min = '0';
      input.max = '9999';
      input.value = trip.manual_blocks ?? trip.blocks;
      input.required = true;
      field.append(label('blocks'), input);
      const button = document.createElement('button');
      button.className = 'journey-secondary';
      button.textContent = label('saveBlocks');
      const message = document.createElement('span');
      message.setAttribute('role', 'status');
      form.append(title, score);
      if (trip.audit_blocks > 0 || trip.audit_warnings > 0) {
        form.append(Object.assign(document.createElement('p'), {
          textContent: tr('toyotaAudits.ratingCounts').replace('{blocks}', format(trip.audit_blocks))
            .replace('{warnings}', format(trip.audit_warnings))
        }));
      }
      if (trip.crew_recorded === false) {
        const crewField = document.createElement('label');
        crewField.className = 'flex items-center gap-2';
        const crewInput = document.createElement('input');
        crewInput.type = 'checkbox';
        crewInput.checked = trip.crew_confirmed;
        crewField.append(crewInput, label('confirmedCrew'));
        const crewMessage = document.createElement('span');
        crewMessage.setAttribute('role', 'status');
        crewInput.addEventListener('change', async () => {
          crewInput.disabled = true;
          crewMessage.textContent = '';
          const shownScope = scope;
          try {
            await rpc('journey_rating_set_confirmed_crew', { p_journey_id: trip.id, p_confirmed: crewInput.checked });
            if (scope === shownScope) await load();
          } catch {
            crewInput.checked = trip.crew_confirmed;
            crewMessage.textContent = label('saveFailed');
          } finally {
            crewInput.disabled = false;
          }
        });
        form.append(crewField, crewMessage);
      }
      form.append(field);
      if (scope.p_mode === 'car_transporter') {
        const deduction = document.createElement('span');
        deduction.className = 'text-sm';
        deduction.textContent = label('blockDeduction');
        form.append(deduction);
      }
      form.append(button, message);
      form.addEventListener('submit', async event => {
        event.preventDefault();
        button.disabled = true;
        input.disabled = true;
        message.textContent = '';
        const shownScope = scope;
        try {
          await rpc('journey_rating_set_blocks', { p_journey_id: trip.id, p_quantity: input.valueAsNumber });
          if (scope === shownScope) await load();
        } catch {
          message.textContent = label('saveFailed');
        } finally {
          button.disabled = false;
          input.disabled = false;
        }
      });
      details.append(form);
    }
    return details;
  }

  function missingMetrics(entry) {
    return [
      !entry.has_identity && label('missingIdentity'),
      !entry.valid_trips && label('missingTrip'),
      !entry.has_eco && label('missingEco'),
      !entry.has_orders && label('missingOrders')
    ].filter(Boolean);
  }

  function renderPersonal(report) {
    const details = report.details;
    const hasScore = report.score != null;
    const rankLabel = report.month_closed === false ? 'personalRankOpen' : 'personalRank';
    const summary = [
      hasScore ? label('personalTotal', { score: format(report.score) }) : label('noPersonalScore'),
      report.place != null && details?.ranked_count != null && label(rankLabel, {
        place: format(report.place), total: format(details.ranked_count)
      }),
    ].filter(Boolean).join(', ');
    status.textContent = [
      summary,
      hasScore && (report.partial || report.month_closed === false) && label('personalProvisional'),
      hasScore && details?.traffic_accident_count === undefined && label('personalDetailsUnavailable'),
      ...(details && !hasScore ? missingMetrics(details) : [])
    ].filter(Boolean).join(' · ');
    if (!details && !hasScore) return;

    const metrics = [
      [label('personalCmrScore'), format(details?.order_score)],
      [label('personalMileageScore'), format(details?.distance_score)],
      [tr('reports.eco'), format(details?.eco)],
      [label('trafficAccidents'), format(details?.traffic_accident_count)],
      [label('cargoDamage'), format(details?.cargo_damage_count)]
    ];
    if (scope.p_mode === 'car_transporter') {
      metrics.push([label('blocks'), format(details?.block_count)]);
    }
    personalDetails.replaceChildren(...metrics.map(([name, value]) => {
      const item = document.createElement('div');
      item.className = 'rounded-lg border border-slate-400/30 p-3';
      const term = document.createElement('dt');
      term.textContent = name;
      const description = document.createElement('dd');
      description.className = 'mt-1 font-semibold';
      description.textContent = value;
      item.append(term, description);
      return item;
    }));
    personalDetails.hidden = false;
  }

  function renderRow(entry) {
    const row = document.createElement('tr');
    row.className = 'border-t border-slate-400/30';
    if (entry.place === 1) row.classList.add('font-semibold');
    const score = entry.score == null ? missingMetrics(entry).join(', ') : format(entry.score);
    const orders = entry.orders_per_day == null ? '—' : `${format(entry.orders_per_day)} (${format(entry.orders)})`;
    const coverage = entry.covered_days == null ? '—' : label('coverageDays', {
      covered: format(entry.covered_days), total: format(entry.calendar_days)
    });
    const incidentScore = entry.incident_score == null ? '—'
      : `${format(entry.incident_score)} (${label('incidentRate', { rate: format(entry.incidents_per_100_days) })})`;
    for (const value of [
      format(entry.place), driverNameLink(entry.driver_name, Number(scope.p_month.slice(0, 4)), undefined, { mode: scope.p_mode }), score,
      format(entry.distance), format(entry.distance_per_day),
      format(entry.distance_score), entry.has_eco ? format(entry.eco) : '—',
      orders, format(entry.order_score), coverage, format(entry.cargo_damage_count),
      format(entry.traffic_accident_count), incidentScore, tripsCell(entry.trips)
    ]) {
      const cell = row.insertCell();
      cell.className = 'p-3 align-top';
      cell.append(value);
    }
    return row;
  }

  function renderBenchmarks(values = {}) {
    const metrics = [
      ['distance', label('distancePerDay')],
      ['orders', label('ordersPerDay')],
      ['incidents', label('incidentsPer100Days')]
    ];
    benchmarkRows.replaceChildren(...metrics.map(([key, title]) => {
      const row = document.createElement('tr');
      for (const value of [title, format(values[key]?.[0]), format(values[key]?.[1])]) {
        const cell = row.insertCell();
        cell.className = 'p-2';
        cell.textContent = value;
      }
      return row;
    }));
    benchmarks.hidden = Object.keys(values).length === 0;
  }

  async function load() {
    if (!scope) return;
    const current = ++request;
    status.textContent = tr('loading');
    previous.disabled = next.disabled = true;
    winner.hidden = results.hidden = true;
    if (personal) personalDetails.hidden = true;
    try {
      const searching = Boolean(scope.p_search);
      const report = await rpc(searching ? 'journey_driver_rating_search' : 'journey_driver_rating', { ...scope, p_page: page });
      if (current !== request) return;
      if (personal) {
        renderPersonal(report);
        return;
      }
      body.replaceChildren(...report.rows.map(renderRow));
      renderBenchmarks(report.benchmarks);
      results.hidden = !report.total;
      const pageCount = Math.max(1, Math.ceil(report.total / pageSize));
      previous.disabled = page === 0;
      next.disabled = page + 1 >= pageCount;
      pageLabel.textContent = label('page', { page: page + 1, total: pageCount });
      status.textContent = !report.total ? label(searching ? 'noDriverMatches' : 'empty')
        : [
          !report.month_closed && label('openMonth'),
          report.partial > 0 && label('partial', { count: format(report.partial) }),
          report.incomplete > 0 && label('incomplete', { count: format(report.incomplete) })
        ].filter(Boolean).join(' ');
      winner.hidden = !report.winners.length;
      const [prefix, suffix = ''] = label(report.month_closed && !report.partial ? 'winners' : 'leaders').split('{drivers}');
      const year = Number(scope.p_month.slice(0, 4));
      winner.replaceChildren(prefix, ...report.winners.flatMap((entry, index) => [
        index ? ', ' : '', driverNameLink(entry.driver_name, year, undefined, { mode: scope.p_mode }), ' (' + format(entry.score) + ')'
      ]), suffix);
    } catch {
      if (current === request) status.textContent = label('loadFailed');
    }
  }

  function show() {
    scope = { p_month: month.value + '-01', p_mode: personal ? defaultFleet : fleet.value };
    const search = driverSearch.value.trim();
    if (!personal && search) scope.p_search = search;
    page = 0;
    return load();
  }

  panel.addEventListener('toggle', () => {
    if (panel.open) return scope ? load() : show();
  });
  filters.addEventListener('submit', event => {
    event.preventDefault();
    show();
  });
  previous.addEventListener('click', () => { page--; load(); });
  next.addEventListener('click', () => { page++; load(); });

  const refresh = () => {
    if (panel.open) return scope ? load() : show();
  };
  if (!isAdmin) return refresh;
  const importPanel = panel.querySelector('[data-rating-import]');
  const form = importPanel.querySelector('form');
  const file = form.elements.file;
  const previewButton = form.querySelector('[type=submit]');
  const apply = importPanel.querySelector('[data-rating-apply]');
  const importStatus = importPanel.querySelector('[data-rating-import-status]');
  let preview;
  let importId;
  let offset = 0;
  importPanel.hidden = false;

  file.addEventListener('change', () => {
    preview = importId = null;
    offset = 0;
    apply.disabled = true;
    importStatus.textContent = '';
  });
  form.addEventListener('submit', async event => {
    event.preventDefault();
    file.disabled = previewButton.disabled = apply.disabled = true;
    preview = importId = null;
    offset = 0;
    importStatus.textContent = tr('loading');
    try {
      preview = await readJourneyOrderFile(file.files[0]);
      importStatus.textContent = label('preview', {
        count: format(preview.included), skipped: format(preview.skipped), duplicates: format(preview.duplicates),
        from: preview.firstLoading, to: preview.lastLoading
      });
      apply.disabled = false;
    } catch (error) {
      importStatus.textContent = label(fileErrors.includes(error.message) ? error.message : 'invalidFile');
    } finally {
      file.disabled = previewButton.disabled = false;
    }
  });

  apply.addEventListener('click', async () => {
    file.disabled = previewButton.disabled = apply.disabled = true;
    const upload = (rows, finish = false) => rpc('journey_rating_import_orders', {
      p_import_id: importId, p_rows: rows, p_finish: finish
    });
    try {
      importStatus.textContent = tr('loading');
      if (!importId) importId = await upload(null);
      while (offset < preview.rows.length) {
        await upload(preview.rows.slice(offset, offset + batchSize));
        offset += batchSize;
        importStatus.textContent = label('progress', { percent: Math.min(100, Math.floor(offset * 100 / preview.rows.length)) });
      }
      await upload(null, true);
      importStatus.textContent = label('imported', {
        count: format(preview.included), skipped: format(preview.skipped), duplicates: format(preview.duplicates)
      });
      preview = importId = null;
      offset = 0;
      form.reset();
      await load();
    } catch (error) {
      if (error.message === 'journey_rating_import_missing') {
        importId = null;
        offset = 0;
      }
      importStatus.textContent = label('importFailed');
      apply.disabled = false;
    } finally {
      file.disabled = previewButton.disabled = false;
    }
  });
  return refresh;
}
