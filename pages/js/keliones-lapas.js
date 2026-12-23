import { t } from '../../i18n.js';
import { compensationRemainder, journeyPdfFields, printJourneyReports, reportResults } from './keliones-pdf.js';
import { isReportPhoto, removeReportPhotos, safePhotoName, uploadReportPhotos } from './report-photos.js';
import { accountingColumns, accountingPdfHtml, defaultAccountingColumns, downloadAccountingCsv, downloadTableCsv, payrollColumns } from './keliones-accounting.js';
import { initPayrollSetup } from './keliones-payroll.js';
import { automaticEcoDailyRate, calculateJourneyBonuses, journeyWorkDays, vilniusCalendarDay } from './keliones-metrics.js';
import { initJourneyOffice } from './keliones-office.js?v=181';
import { initDriverDossier } from './keliones-dossier.js?v=181';
import { initJourneyRating } from './keliones-rating.js?v=179';
import { createDriverWarnings, driverWarningHtml, driverWarningMarkers, incidentYear } from './keliones-incident-warnings.js';

export { journeyWorkDays };

const EXPENSE_TYPES = ['fuel', 'adblue', 'road', 'bridge', 'tunnel', 'fine', 'parking', 'wash', 'service', 'other'];
const PAYMENT_METHODS = ['fuel_card', 'ew_credit', 'personal'];
const EXPENSE_DOCUMENT_BUCKET = 'journey-expense-documents';
const EXPENSE_DECISION_FIELDS = ['expense_type', 'payment_method', 'amount', 'currency'];
const BONUS_FIELDS = ['eco_daily', 'distance_bonus', 'incentive_bonus', 'manager_bonus'];
const TRUCK_BRANDS = {
  mercedes_benz: 'Mercedes-Benz', man: 'MAN', scania: 'Scania', volvo: 'Volvo', renault: 'Renault'
};
const FLEET_BRANDS = {
  truck: ['mercedes_benz', 'man'],
  car_transporter: ['mercedes_benz', 'scania', 'volvo', 'renault']
};
const INCIDENT_FIELDS = [
  ['fuel_theft_count', 'FuelThefts'],
  ['traffic_accident_count', 'TrafficAccidents'],
  ['cargo_defect_count', 'CargoDefects']
];
const JOURNEY_HISTORY_COLUMNS = [
  'id', 'driver_id', 'truck_number', 'driver_name', 'co_driver_name', 'transport_mode', 'truck_brand',
  'started_at', 'ended_at', 'start_odometer', 'end_odometer', 'start_fuel', 'end_fuel',
  'report_progress',
  'report_board_l100', 'report_eco_score', 'report_approved_at', 'start_basis', 'start_requested_date', 'start_date_status', 'start_fuel_review',
  ...INCIDENT_FIELDS.map(([column]) => column), 'fuel_stolen_liters', 'fuel_purchased_override',
  'journey_fuel_purchased', 'journey_bonus_summary'
].join(',');
const JOURNEY_COLUMNS = JOURNEY_HISTORY_COLUMNS + ',' + [
  'start_left_reading', 'start_right_reading', 'start_left_liters', 'start_right_liters',
  'end_left_reading', 'end_right_reading', 'end_left_liters', 'end_right_liters'
].join(',');
const CURRENCIES = [
  'EUR', 'GBP', 'PLN', 'CZK', 'HUF', 'RON', 'CHF', 'NOK', 'SEK', 'DKK', 'ISK',
  'ALL', 'BAM', 'BYN', 'GEL', 'MDL', 'MKD', 'RSD', 'RUB', 'TRY', 'UAH', 'AMD', 'AZN'
];
const COUNTRIES = [
  'AD', 'AL', 'AM', 'AT', 'AZ', 'BA', 'BE', 'BG', 'BY', 'CH', 'CY', 'CZ', 'DE', 'DK', 'EE', 'ES',
  'FI', 'FR', 'GB', 'GE', 'GR', 'HR', 'HU', 'IE', 'IS', 'IT', 'LI', 'LT', 'LU', 'LV', 'MC', 'MD',
  'ME', 'MK', 'MT', 'NL', 'NO', 'PL', 'PT', 'RO', 'RS', 'RU', 'SE', 'SI', 'SK', 'SM', 'TR', 'UA', 'VA', 'XK'
];

const truckNumber = input => input.trim().toUpperCase().replace(/[\s-]/g, '');
const TRUCK_NUMBER_PATTERN = /^[A-Z0-9]{2,20}$/;
const expenseHasLiters = type => type === 'fuel' || type === 'adblue';
const expenseWithoutAmount = (type, payment) => expenseHasLiters(type) && payment === 'fuel_card';
const requiresDecision = entry => entry.payment_method === 'personal' || entry.expense_type === 'fine';
const hasError = (error, key) => error?.message === key;
const searchText = value => value.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().trim();
function isSunday(value) {
  return new Date(value + 'T00:00:00Z').getUTCDay() === 0;
}

function lastVilniusSunday() {
  const day = new Date(vilniusCalendarDay(Date.now()) * 86400000);
  day.setUTCDate(day.getUTCDate() - day.getUTCDay());
  return day.toISOString().slice(0, 10);
}

function nextSunday(date) {
  const day = new Date(date + 'T00:00:00Z');
  day.setUTCDate(day.getUTCDate() + (7 - day.getUTCDay()) % 7);
  return day.toISOString().slice(0, 10);
}

function reportSaturday(start, now = Date.now()) {
  const day = new Date(vilniusCalendarDay(now) * 86400000);
  day.setUTCDate(day.getUTCDate() - (day.getUTCDay() + 1) % 7);
  if (day.getTime() < vilniusCalendarDay(start) * 86400000) day.setUTCDate(day.getUTCDate() + 7);
  return day.toISOString().slice(0, 10) + 'T23:59';
}

async function allRows(query) {
  const pageSize = 200;
  const rows = [];
  for (let offset = 0; ; offset += pageSize) {
    const { data, error } = await query().range(offset, offset + pageSize - 1);
    if (error) throw error;
    rows.push(...data);
    if (data.length < pageSize) return rows;
  }
}

function makeElement(tag, text, className) {
  const element = document.createElement(tag);
  element.textContent = text;
  if (className) element.className = className;
  return element;
}

export async function initKelionesLapas({ supabase, user, profile } = {}) {
  const root = document.getElementById('journeyPage');
  if (!root || !supabase || !user || !profile || profile.is_active === false) return;
  const find = id => root.querySelector('#journey' + id);
  const tr = key => t('trip.' + key);
  const driverWarnings = createDriverWarnings(root, rpc, tr);
  const tripYear = journey => incidentYear(journey.ended_at ?? undefined);
  async function prepareDriverWarningMarkup(journeys) {
    const records = await driverWarnings.records(journeys.map(tripYear)).catch(() => []);
    const byYear = new Map();
    for (const row of records) {
      if (!byYear.has(row.year)) byYear.set(row.year, []);
      byYear.get(row.year).push(row);
    }
    return (journey, name, id) => name
      ? driverWarningHtml(driverWarnings.lookup(byYear.get(tripYear(journey)) ?? [], name, id, journey.transport_mode), tr, true) : '';
  }
  const isAdmin = profile.role === 'admin';
  const instructorFleet = profile.role === 'instructor' ? 'car_transporter'
    : profile.role === 'truck_instructor' ? 'truck' : null;
  const canManageReports = isAdmin || Boolean(instructorFleet);
  const renderClaims = canManageReports ? initJourneyOffice({
    find, tr, supabase, rpc, allRows, canEditTrip, canImportToyota: isAdmin || instructorFleet === 'car_transporter',
    refresh, updateReviewBadges, driverWarnings, driverNameLink, selectedId: () => selected?.id
  }) : () => {};
  const canReviewStartDates = canManageReports;
  const canDrive = isAdmin || ['driver', 'master_driver', 'truck_driver', 'truck_master_driver'].includes(profile.role);
  const canSeeFuelRates = isAdmin || !canDrive;
  const canExportHistory = isAdmin || !canDrive;
  let canReview = isAdmin;
  const mode = (profile.effective_transport_mode || profile.transport_mode) === 'truck'
    ? 'truck' : 'car_transporter';
  const maxFuelBalance = 9999999.999;
  const refreshRating = canManageReports || canDrive ? initJourneyRating({
    panel: find('DriverRating'), tr, rpc, isAdmin, driverNameLink, personal: !canManageReports,
    defaultFleet: canManageReports ? instructorFleet : mode
  }) : undefined;
  const brandOptions = FLEET_BRANDS[mode].map(brand => [brand, TRUCK_BRANDS[brand]]);
  const locale = document.documentElement.lang || 'lt';
  const date = new Intl.DateTimeFormat(locale, {
    dateStyle: 'short', timeStyle: 'short', timeZone: 'Europe/Vilnius'
  });
  const number = new Intl.NumberFormat(locale, { maximumFractionDigits: 3 });
  const fuelRate = new Intl.NumberFormat(locale, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  const money = (amount, currency) => amount == null || currency == null ? '—' : new Intl.NumberFormat(locale, {
    style: 'currency', currency, currencyDisplay: 'code', minimumFractionDigits: 2, maximumFractionDigits: 2
  }).format(amount);
  const countryNames = new Intl.DisplayNames(canManageReports ? 'lt' : locale, { type: 'region' });
  const country = code => countryNames.of(code) || code;
  const countryOptions = COUNTRIES.map(code => [code, country(code)])
    .sort((a, b) => a[1].localeCompare(b[1], canManageReports ? 'lt' : locale));
  const liters = value => number.format(value) + ' ' + tr('literUnit');
  const km = value => number.format(value) + ' km';

  const start = find('Start');
  const finish = find('Finish');
  const expensesSection = find('Expenses');
  const summarySection = find('Summary');
  if (canManageReports) expensesSection.before(summarySection);
  const shortcuts = find('Shortcuts');
  const goToFinish = find('GoToFinish');
  const reportApprovalActions = find('ReportApprovalActions');
  const finishUnavailable = find('FinishUnavailable');
  const expense = find('ExpenseForm');
  const adminExpense = find('AdminExpense');
  const adminExpenseFields = adminExpense.elements;
  const adminExpenseStatus = find('AdminExpenseStatus');
  const incidents = find('Incidents');
  const editIncidents = find('EditIncidents');
  const incidentInputs = incidents.elements;
  const dossier = initDriverDossier({ find, tr, t, rpc, number, km, locale, incidentFields: INCIDENT_FIELDS,
    incidentInputs, driverNameLink, dossierModes: isAdmin ? ['truck', 'car_transporter'] : [instructorFleet].filter(Boolean),
    refreshWarnings: () => {
      driverWarnings.refresh();
      if (canManageReports && historyMisconductFilter.value !== 'all') applyHistoryFilters();
    } });
  function driverNameLink(name, year, driverId, {
    journeyId, secondary, mode, counts, warningFleet = mode, dossierYear = journeyId ? null : year
  } = {}) {
    const label = counts ? makeElement('span', name) : driverWarnings.name(name, year, driverId, false, warningFleet);
    if (counts) label.append(...driverWarningMarkers(counts, tr));
    if (!name || !canManageReports) return label;
    const button = makeElement('button', '', 'text-left underline underline-offset-2');
    button.type = 'button';
    button.title = tr('dossier.open');
    button.setAttribute('aria-haspopup', 'dialog');
    button.append(label, driverWarnings.taskBadge(name, driverId));
    button.addEventListener('click', event => {
      event.preventDefault();
      void dossier.open({ name, year: dossierYear, driverId, journeyId, secondary, mode }, button);
    });
    return button;
  }

  function tripDriverTitle(truck, name, fleet, year, driverId, journeyId) {
    const heading = makeElement('p', '', 'font-semibold');
    heading.append(truck + ' · ', driverNameLink(name, year, driverId, { journeyId, mode: journeyId ? undefined : fleet, warningFleet: fleet }),
      ' · ' + tr('fleetNames.' + fleet));
    return heading;
  }
  const expenseDocuments = find('ExpenseDocuments');
  const expenseDocumentInput = find('ExpenseDocumentInput');
  const expenseDocumentCamera = find('ExpenseDocumentCamera');
  const expenseDocumentTakePhoto = find('ExpenseDocumentTakePhoto');
  const expenseDocumentList = find('ExpenseDocumentList');
  const expenseDocumentStatus = find('ExpenseDocumentStatus');
  const expensePhotos = new Set();
  const history = find('History');
  const historyLabel = find('HistoryLabel');
  const status = find('Status');
  const handoverStatus = find('Handover');
  const startFuelSummary = find('StartFuelSummary');
  const previousEndHint = find('PreviousEnd');
  const retry = find('Retry');
  const checkReadings = find('ReadHandover');
  const coDriverButton = find('AddCoDriver');
  const startFields = start.elements;
  const startManager = find('StartManager');
  const historyFilter = find('HistoryFilter');
  const historyApprovalFilter = find('HistoryApprovalFilter');
  const historySort = find('HistorySort');
  const historyMisconductFilter = find('HistoryMisconductFilter');
  find('HistoryMisconductField').hidden = !canManageReports;
  let creatingReport = false;
  let crewAvailable = true;
  const startReviews = find('StartReviews');
  const startReviewList = find('StartReviewList');
  const startReviewStatus = find('StartReviewStatus');
  const reloadStartReviews = find('ReloadStartReviews');
  const refreshStartDecision = find('RefreshStartDecision');
  const editStartDate = find('EditStartDate');
  const startDateCorrection = find('StartDateCorrection');
  const correctedDate = startDateCorrection.elements.date;
  const finishFields = finish.elements;
  const expenseFields = expense.elements;
  const expensePayment = find('ExpensePayment');
  const expenseDetails = find('ExpenseDetails');
  const fuelReviews = find('FuelReviews');
  const fuelReviewList = find('FuelReviewList');
  const fuelReviewStatus = find('FuelReviewStatus');
  const tankCapacityPanel = find('VehicleTankCapacity');
  const tankCapacityForm = tankCapacityPanel.querySelector('form');
  const tankCapacityInput = tankCapacityForm.elements.capacity;
  const tankCapacitySave = tankCapacityForm.querySelector('button');
  const tankCapacityValue = find('VehicleTankCapacityValue');
  const tankCapacityStatus = find('VehicleTankCapacityStatus');
  let savedTankCapacity;
  const requestStartFuel = find('RequestStartFuel');
  const requestStartFuelForm = requestStartFuel.querySelector('form');
  const expenseManager = find('ExpenseManager');
  const expenseManagerStatus = find('ExpenseManagerStatus');
  let managerListMode;
  let managerListRequest = 0;
  const closedFrom = find('ClosedFrom');
  const closedTo = find('ClosedTo');
  const reportStatus = find('ReportStatus');
  const historyHeading = find('HistoryHeading');
  const historyHead = find('HistoryHead');
  const historyBody = find('HistoryBody');
  const historyPrev = find('HistoryPrev');
  const historyNext = find('HistoryNext');
  const historyCount = find('HistoryCount');
  const newTrip = find('NewTrip');
  const selectVisible = find('SelectVisible');
  const exportCsv = find('ExportCsv');
  exportCsv.hidden = !canExportHistory;
  const exportDialog = find('ExportDialog');
  const exportOptions = find('ExportOptions');
  const exportConfirm = find('ExportConfirm');
  let exportSelection;
  const approvals = find('Approvals');
  const approvalFilter = find('ApprovalFilter');
  const approvalStatus = find('ApprovalStatus');
  const approvalList = find('ApprovalList');
  const reloadApprovals = find('ReloadApprovals');
  const approvalBadge = find('ApprovalBadge');
  const startReviewBadge = find('StartReviewBadge');
  const linkedExpenseId = new URLSearchParams(location.search).get('journeyApproval')?.toLowerCase();
  const printSelected = find('PrintSelected');
  const accountingPdf = find('AccountingPdf');
  const accountingCsv = find('AccountingCsv');
  const payrollButton = find('PayrollCreate');
  initPayrollSetup({
    find, rpc, mode, instructorFleet,
    loadSelection: async () => {
      const rows = await exportHistoryRows('id,started_at,ended_at,transport_mode');
      const olderIds = rows.filter(row => row.ended_at && !row.transport_mode).map(row => row.id);
      if (!olderIds.length) return rows;
      const fleetById = new Map();
      for (let offset = 0; offset < olderIds.length; offset += 100) {
        const batch = await rpc('journey_accounting_rows', { p_ids: olderIds.slice(offset, offset + 100) });
        for (const { journey } of batch) fleetById.set(journey.id, journey.transport_mode);
      }
      return rows.map(row => ({ ...row, transport_mode: row.transport_mode || fleetById.get(row.id) }));
    }
  });
  const bonusesPanel = find('Bonuses');
  const bonusForm = find('BonusForm');
  const bonusFields = find('BonusFields');
  const bonusStatus = find('BonusStatus');
  const bonusTotal = find('BonusTotal');
  const bonusAppliedEco = find('BonusAppliedEco');
  const saveBonuses = find('SaveBonuses');
  let savedBonuses;
  const savingBonuses = new Set();
  let accountingBusy = false;
  const edit = find('Edit');
  const editButton = find('EditButton');
  const editFields = find('EditFields');
  const editIdentity = find('EditIdentity');
  const editReadings = find('EditReadings');
  const editMetrics = find('EditMetrics');
  const editHeading = find('EditHeading');
  const saveEdit = find('SaveEdit');
  const editTimeZone = find('EditTimeZone');
  const editStatus = find('EditStatus');
  const search = find('Search');
  const fleetLookup = find('FleetLookup');
  const fleetStatus = find('FleetStatus');
  const fleetUseScore = find('FleetUseScore');
  const fleetUseFuel = find('FleetUseFuel');
  const localDateTime = new Intl.DateTimeFormat('sv-SE', {
    dateStyle: 'short', timeStyle: 'medium', timeZone: 'Europe/Vilnius', hourCycle: 'h23'
  });
  const localTime = value => localDateTime.format(new Date(value)).replace(' ', 'T');
  const editInputs = new Map();
  let fleetRequest = 0;
  let fleetScore = null;
  let fleetFuelRate = null;

  let activeJourney = null;
  let selected = null;
  let selectedCrew = [];
  let pendingExpenseIds = new Set();
  let checkedTruck = '';
  let previous = null;
  let lookupVersion = 0;
  let startFuelRequest = 0;
  let lookupTimer;
  let startDateEdited = false;
  let busy = false;
  let startRequestId;
  let expenseDraft;
  let editedExpense;
  let historyRows = [];
  let historyPage = 0;
  let historyCursors = [null];
  let historyHasNext = false;
  let historyLoading = false;
  let historyRequest = 0;
  let historyTimer;
  let historyController;
  let historyExporting = false;
  let allFilteredSelected = false;
  let pdfBusy = false;
  let approvalRequest = 0;
  let startReviewRequest = 0;
  let openingApprovalLink = false;
  let pendingCounts;
  let mailRows = new Map();
  const reportSelection = new Map();
  const historyFilters = new Map();
  const historyPageSize = 50;

  for (const form of [start, edit, finish]) {
    form.addEventListener('keydown', event => {
      if (event.key === 'Enter' && event.target.matches('input[type="number"]')) {
        event.preventDefault();
      }
    });
  }

  function isEditingTrip() {
    return !edit.hidden || [start, finish].some(form => !form.hidden && form.contains(document.activeElement));
  }

  function jumpTo(section) {
    section.scrollIntoView({ block: 'start' });
    section.querySelector('h2').focus({ preventScroll: true });
  }

  find('GoToExpenses').addEventListener('click', () => jumpTo(expensesSection));
  find('BackToHistory').addEventListener('click', () => {
    historyLabel.open = true;
    historyLabel.scrollIntoView({ block: 'start' });
    historyHeading.focus({ preventScroll: true });
  });
  goToFinish.addEventListener('click', () => {
    if (busy || !selected) return;
    if (selected.ended_at) {
      if (canEditTrip(selected)) openEdit('ended_at');
      else jumpTo(find('Details'));
    } else if (!finish.hidden) {
      jumpTo(finish);
    }
  });
  function approveReport() {
    if (busy || !canEditTrip(selected) || !selected.ended_at || selected.report_approved_at) return;
    if (!edit.hidden && [...editInputs.values()].some(({ input, initial }) => input.value !== initial)) {
      setStatus('reportApproval.saveReportFirst', true);
      jumpTo(edit);
      return;
    }
    if (savingBonuses.has(selected.id) || (bonusesPanel.open && savedBonuses && hasUnsavedBonuses())) {
      bonusStatus.textContent = tr('reportApproval.saveBonusesFirst');
      bonusesPanel.scrollIntoView({ block: 'start' });
      return;
    }
    if (!window.confirm(tr('reportApproval.confirm'))) return;
    const journeyId = selected.id;
    return run(async () => {
      await rpc('journey_approve_report', { p_id: journeyId });
      await refresh(journeyId);
      setStatus('reportApproval.saved');
    }, mutationFailed);
  }
  find('ApproveReport').addEventListener('click', approveReport);

  function setStatus(key = '', error = false, code = '') {
    const target = !edit.hidden ? editStatus : !adminExpense.hidden ? adminExpenseStatus : status;
    if (target !== status) status.textContent = '';
    target.textContent = key ? tr(key) + (code ? ' (' + code + ')' : '') : '';
    target.classList.toggle('text-red-300', error);
    target.classList.toggle('text-slate-300', !error);
    editStatus.hidden = target !== editStatus || !key;
    adminExpenseStatus.hidden = target !== adminExpenseStatus || !key;
  }

  function options(select, entries, placeholder) {
    select.replaceChildren();
    if (placeholder) {
      const option = new Option(tr(placeholder), '');
      option.disabled = true;
      select.add(option);
    }
    entries.forEach(([value, label]) => select.add(new Option(label, value)));
    if (placeholder) select.value = '';
  }

  function clearInherited(input) {
    if (input.readOnly) input.value = '';
    input.readOnly = false;
  }

  function resetHandover() {
    clearTimeout(lookupTimer);
    lookupVersion++;
    checkedTruck = '';
    previous = null;
    [startFields.odometer, startFields.totalFuel].forEach(clearInherited);
    handoverStatus.textContent = '';
    applyStartDateRules();
    applyStartBrand();
  }

  function tankLabels(tankMode, brand) {
    if (tankMode !== 'truck') return [tr('largeTank'), tr('smallTank')];
    if (brand === 'mercedes_benz') return [tr('leftTank') + ' (790 l)', tr('rightTank') + ' (390 l)'];
    if (brand === 'man') return [tr('leftTank') + ' (580 l)', tr('rightTank') + ' (580 l)'];
    return [tr('leftTank'), tr('rightTank')];
  }

  function tankReadingMax(tankMode, brand) {
    return tankMode === 'truck' ? (brand === 'man' ? 68 : 65) : 4999999.999;
  }

  function clearFleetResult() {
    fleetRequest++;
    fleetScore = null;
    fleetFuelRate = null;
    fleetStatus.textContent = '';
    fleetLookup.disabled = false;
    fleetUseScore.hidden = true;
    fleetUseFuel.hidden = true;
  }

  function fleetComparison(label, stored, measured, unit) {
    if (measured == null) return tr(label) + ' · ' + tr('admin.fleetMetricMissing');
    const shown = number.format(measured) + ' ' + unit;
    if (stored == null) return tr(label) + ' · ' + shown + ' · ' + tr('admin.fleetNoStoredReading');
    const difference = Number((stored - measured).toFixed(3));
    const result = difference === 0
      ? tr('admin.fleetMatch')
      : tr('admin.fleetMismatch') + ' ' + (difference > 0 ? '+' : '') + number.format(difference) + ' ' + unit;
    return tr(label) + ' · ' + tr('admin.fleetStored') + ' ' + number.format(stored) + ' ' + unit
      + ' · Fleethand ' + shown + ' · ' + result;
  }

  function closeEdit() {
    edit.hidden = true;
    editButton.setAttribute('aria-expanded', 'false');
    editInputs.clear();
    editIdentity.replaceChildren();
    editReadings.replaceChildren();
    editMetrics.replaceChildren();
    editMetrics.hidden = true;
    editStatus.hidden = true;
    clearFleetResult();
  }

  function addEditField(key, label, type, attributes = {}, original = selected[key]) {
    const input = document.createElement('input');
    input.name = key;
    input.type = type;
    for (const [attribute, value] of Object.entries(attributes)) input.setAttribute(attribute, value);
    if (original != null) input.value = type === 'datetime-local' ? localTime(original) : String(original);
    editInputs.set(key, { input, initial: input.value });
    const field = makeElement('label', '', 'journey-field');
    field.append(makeElement('span', label), input);
    return field;
  }

  function editFuelBalance(stage) {
    const fuel = editInputs.get(stage + '_fuel')?.input;
    if (fuel) return fuel.value && fuel.validity.valid ? fuel.valueAsNumber : null;
    const left = editInputs.get(stage + '_left_reading')?.input;
    const right = editInputs.get(stage + '_right_reading')?.input;
    if (left && editInputs.get('fleet').input.value.startsWith('car_transporter:')) {
      if (!left.value || !right.value || !left.validity.valid || !right.validity.valid) return null;
      return Number((left.valueAsNumber + right.valueAsNumber).toFixed(3));
    }
    return selected[stage + '_fuel'];
  }

  function updateEditFuelPreview() {
    const input = editInputs.get('fuel_purchased_override')?.input;
    const journey = input ? {
      ...selected,
      fuel_purchased_override: input.value ? input.valueAsNumber : null,
      start_fuel: editFuelBalance('start'),
      end_fuel: editFuelBalance('end')
    } : selected;
    const fuel = reportResults({ journey, fuel_purchased: selected.journey_fuel_purchased });
    find('EditFuelConsumed').textContent = fuel.consumed == null ? '—' : liters(fuel.consumed);
    find('EditFuelRates').hidden = !canSeeFuelRates || !(selected.ended_at || fuel.progress);
    for (const [id, value] of [
      ['EditSavedBoardRate', fuel.boardRate], ['EditActualRate', fuel.actualRate],
      ['EditRateDifference', fuel.rateDifference]
    ]) find(id).textContent = value == null ? '—' : fuelRate.format(value);
  }

  function addEditTankFields(stage, fleet, total, value) {
    const tanks = makeElement('div', '', 'grid gap-3');
    const readings = ['left', 'right'].map(side => addEditField(
      stage + '_' + side + '_reading', '', 'number', { required: '', min: 0, step: 0.001 }
    ));
    const hint = makeElement('p', tr('admin.tankBalanceSaveHint'), 'text-xs text-slate-300');
    const updateBalance = () => {
      const balance = editFuelBalance(stage);
      value.textContent = balance == null ? '—' : liters(balance);
      updateEditFuelPreview();
    };
    const applyTankSettings = () => {
      const [tankMode, brand] = fleet.value.split(':');
      const unit = tankMode === 'truck' ? 'cm' : tr('literUnit');
      const labels = tankLabels(tankMode, brand);
      const max = tankReadingMax(tankMode, brand);
      readings.forEach((field, index) => {
        field.firstElementChild.textContent = labels[index] + ' · ' + unit;
        field.lastElementChild.max = max;
      });
      hint.hidden = tankMode !== 'truck';
    };
    applyTankSettings();
    readings.forEach(field => field.lastElementChild.addEventListener('input', updateBalance));
    fleet.addEventListener('change', () => {
      applyTankSettings();
      updateBalance();
    });
    tanks.append(total, ...readings, hint);
    return tanks;
  }

  function openEdit(focusField) {
    closeEdit();
    closeAdminExpenseEditor();
    const editable = canEditTrip(selected);
    editHeading.textContent = tr(editable ? 'admin.edit' : 'review.title');
    editFields.hidden = saveEdit.hidden = editTimeZone.hidden = !editable;
    edit.hidden = false;
    editButton.setAttribute('aria-expanded', 'true');
    const purchasedField = find('EditFuelPurchased');
    find('FuelOverrideHint').hidden = !editable;
    if (editable) {
      const field = addEditField('fuel_purchased_override', tr('admin.fuelPurchasedLiters'), 'number', {
        min: 0, max: 999999999.999, step: 0.001, 'aria-describedby': 'journeyFuelOverrideHint'
      });
      field.lastElementChild.placeholder = selected.journey_fuel_purchased ?? '';
      field.lastElementChild.addEventListener('input', updateEditFuelPreview);
      purchasedField.replaceChildren(field);
    } else {
      const quantity = selected.fuel_purchased_override ?? selected.journey_fuel_purchased;
      purchasedField.replaceChildren(
        makeElement('p', tr('fuelPurchased'), 'text-sm text-slate-300'),
        makeElement('p', quantity == null ? '—' : liters(quantity), 'font-semibold')
      );
    }
    if (!editable) {
      updateEditFuelPreview();
      jumpTo(edit);
      lookupFleet();
      return;
    }
    const required = { required: '' };
    const driverField = addEditField('driver_name', tr('driver'), 'text', { ...required, maxlength: 120 });
    const coDriverField = addEditField('co_driver_name', tr('coDriver'), 'text', { maxlength: 120 });
    const secondDriver = selectedCrew.find(driver => driver.driver_id !== selected.driver_id);
    driverField.firstElementChild.append(driverWarnings.name(selected.driver_name, tripYear(selected), selected.driver_id, true));
    coDriverField.firstElementChild.append(driverWarnings.name(selected.co_driver_name, tripYear(selected), secondDriver?.driver_id, true));
    editIdentity.append(
      addEditField('truck_number', tr('truck'), 'text', { ...required, maxlength: 20 }),
      driverField, coDriverField
    );

    const fleet = document.createElement('select');
    fleet.name = 'fleet';
    options(fleet, [
      ...(!selected.truck_brand ? [['', tr('admin.legacyFleet')]] : []),
      ...Object.entries(FLEET_BRANDS).filter(([fleetMode]) => isAdmin || fleetMode === instructorFleet)
        .flatMap(([fleetMode, brands]) => brands.map(brand => [
        fleetMode + ':' + brand, tr('fleetNames.' + fleetMode) + ' · ' + TRUCK_BRANDS[brand]
      ]))
    ]);
    if (selected.truck_brand) fleet.value = selected.transport_mode + ':' + selected.truck_brand;
    editInputs.set('fleet', { input: fleet, initial: fleet.value });
    const fleetField = makeElement('label', '', 'journey-field');
    fleetField.append(makeElement('span', tr('brand')), fleet);
    editIdentity.append(fleetField);

    const progress = selected.ended_at ? null : selected.report_progress;
    const stages = selected.ended_at ? ['start', 'end'] : progress ? ['start', 'progress'] : ['start'];
    const stageFields = stages.map(stage => {
      const startStage = stage === 'start';
      const interim = stage === 'progress';
      const dateKey = interim ? 'progress.measured_at' : startStage ? 'started_at' : 'ended_at';
      const dateLabel = interim ? 'reports.lastProgress' : startStage ? 'startedAt' : 'admin.endDateTime';
      const odometerKey = interim ? 'progress.odometer' : stage + '_odometer';
      const odometerLabel = interim ? 'reports.progressOdometer' : stage + 'Odometer';
      const fuelLabel = tr(interim ? 'reports.progressFuel' : stage + 'Fuel');
      const fuel = interim ? progress.fuel : selected[stage + '_fuel'];
      const fields = [
        addEditField(dateKey, tr(dateLabel), 'datetime-local', { ...required, step: 1 },
          interim ? progress.measured_at : selected[dateKey]),
        addEditField(odometerKey, tr(odometerLabel), 'number', { ...required, min: 0, max: 2147483647 },
          interim ? progress.odometer : selected[odometerKey])
      ];
      if (!interim && selected[stage + '_left_reading'] == null) {
        const field = addEditField(stage + '_fuel', fuelLabel, 'number',
          { ...required, min: 0, step: 0.001, max: 9999999.999 });
        field.lastElementChild.addEventListener('input', updateEditFuelPreview);
        fields.push(field);
      } else {
        const total = makeElement('dl', '', 'journey-field');
        const value = makeElement('dd', fuel == null ? '—' : liters(fuel),
          'flex min-h-11 items-center rounded-lg border border-slate-600 bg-slate-800 px-3 font-semibold');
        total.append(makeElement('dt', fuelLabel), value);
        fields.push(interim ? total : addEditTankFields(stage, fleet, total, value));
      }
      return fields;
    });
    for (let index = 0; index < stageFields[0].length; index++) {
      const row = makeElement('div', '', stages.length === 2 ? 'grid grid-cols-2 gap-3' : 'grid gap-3 sm:grid-cols-2');
      row.append(...stageFields.map(fields => fields[index]));
      editReadings.append(row);
    }
    const metric = { min: 0, max: 99999.99, step: 0.01 };
    if (selected.ended_at || progress) {
      editMetrics.hidden = false;
      const boardKey = progress ? 'progress.board_l100' : 'report_board_l100';
      const scoreKey = progress ? 'progress.eco_score' : 'report_eco_score';
      editMetrics.append(
        addEditField(boardKey, tr('reports.board'), 'number', metric, progress ? progress.board_l100 : selected[boardKey]),
        addEditField(scoreKey, tr('reports.eco'), 'number', metric, progress ? progress.eco_score : selected[scoreKey])
      );
    }
    updateEditFuelPreview();
    jumpTo(edit);
    if (focusField) editInputs.get(focusField)?.input.focus();
  }

  function setupTanks(formId, fields, tankMode, brand) {
    const [left, right] = tankLabels(tankMode, brand);
    const unit = tankMode === 'truck' ? 'cm' : tr('literUnit');
    find(formId + 'LeftLabel').textContent = left + ' · ' + unit;
    find(formId + 'RightLabel').textContent = right + ' · ' + unit;
    const max = tankReadingMax(tankMode, brand);
    fields.leftFuel.max = fields.rightFuel.max = max;
  }

  function applyStartBrand() {
    clearStartFuelSummary();
    const brandField = startFields.brand;
    const sameFleet = previous?.transport_mode === mode && FLEET_BRANDS[mode].includes(previous.truck_brand);
    const carriedTotal = sameFleet ? previous.calculated_fuel : null;
    const inherit = sameFleet && (carriedTotal != null || (mode === 'car_transporter'
      && previous.start_left_reading != null && previous.start_right_reading != null));
    if (inherit) brandField.value = previous.truck_brand;
    else if (brandField.disabled) brandField.value = '';
    brandField.disabled = inherit;
    const previousTotal = inherit ? carriedTotal
      ?? (Number(previous.start_left_reading) + Number(previous.start_right_reading)).toFixed(3) : '';
    clearInherited(startFields.totalFuel);
    const max = mode === 'truck' ? maxFuelBalance : tankReadingMax(mode, brandField.value);
    startFields.totalFuel.max = startFields.correctedTotal.max = max;
    if (inherit) {
      startFields.totalFuel.value = previousTotal;
      startFields.totalFuel.readOnly = true;
    }
    const correction = find('StartFuelOverride');
    const inheritedFrom = inherit && !creatingReport ? previous.previous_journey_id : '';
    if (correction.dataset.previous !== inheritedFrom) {
      correction.dataset.previous = inheritedFrom;
      startFields.requestFuelCorrection.checked = false;
      startFields.correctedTotal.value = previousTotal;
    }
    correction.hidden = startFields.requestFuelCorrection.disabled = !inheritedFrom;
    updateStartCorrectionInputs();
    if (checkedTruck) {
      handoverStatus.textContent = carriedTotal != null
        ? tr('fullTank.handover').replace('{total}', liters(carriedTotal))
        : tr(inherit ? 'readingsImported' : previous ? 'odometerImported' : 'enterReadings');
    }
  }

  function updateStartCorrectionInputs() {
    const checkbox = startFields.requestFuelCorrection;
    const hidden = checkbox.disabled || !checkbox.checked;
    find('StartFuelOverrideInputs').hidden = hidden;
    startFields.correctedTotal.disabled = hidden;
  }

  async function rpc(name, args) {
    const { data, error } = await supabase.rpc(name, args);
    if (error) throw error;
    return data;
  }

  function chooseExportFields(fields, exportReport, defaults) {
    exportSelection = { fields, exportReport };
    exportOptions.replaceChildren(...fields.map(([key, label]) => {
      const option = makeElement('label', '', 'flex items-start gap-2 text-sm');
      const input = document.createElement('input');
      input.type = 'checkbox';
      input.checked = defaults?.includes(key) ?? true;
      option.append(input, makeElement('span', label));
      return option;
    }));
    updateExportConfirm();
    exportDialog.showModal();
  }

  function updateExportConfirm() {
    exportConfirm.disabled = !exportOptions.querySelector('input:checked');
  }

  exportOptions.addEventListener('change', updateExportConfirm);
  for (const [id, checked] of [['ExportSelectAll', true], ['ExportClear', false]]) {
    find(id).addEventListener('click', () => {
      exportOptions.querySelectorAll('input').forEach(input => { input.checked = checked; });
      updateExportConfirm();
    });
  }
  find('ExportCancel').addEventListener('click', () => exportDialog.close());
  find('ExportForm').addEventListener('submit', event => {
    event.preventDefault();
    if (!exportSelection || exportConfirm.disabled) return;
    const { fields, exportReport } = exportSelection;
    const checkedFields = [...exportOptions.querySelectorAll('input')]
      .flatMap((input, index) => input.checked ? [fields[index][0]] : []);
    exportSelection = null;
    exportDialog.close();
    exportReport(checkedFields);
  });

  function updatePrintButtons() {
    const unavailable = historyLoading || historyRows.length === 0;
    selectVisible.disabled = unavailable;
    selectVisible.checked = allFilteredSelected && reportSelection.size === 0;
    selectVisible.indeterminate = reportSelection.size > 0;
    printSelected.disabled = unavailable || pdfBusy || (!allFilteredSelected && reportSelection.size === 0);
    exportCsv.disabled = unavailable || !canExportHistory || historyExporting;
    const hasClosed = historyFilter.value !== 'active' && (allFilteredSelected || !reportSelection.size
      || [...reportSelection.values()].some(journey => journey.ended_at));
    accountingPdf.disabled = accountingCsv.disabled = unavailable || !crewAvailable || accountingBusy || !hasClosed;
    payrollButton.disabled = unavailable || !hasClosed || (!allFilteredSelected && reportSelection.size === 0);
  }

  async function printReports(fields) {
    if (!canManageReports || printSelected.disabled) return;
    const preview = window.open('', '_blank');
    if (!preview) {
      reportStatus.textContent = tr('reports.popup');
      return;
    }
    preview.opener = null;
    preview.document.body.textContent = tr('loading');
    pdfBusy = true;
    updatePrintButtons();
    reportStatus.textContent = tr('loading');
    try {
      const selectedRows = await exportHistoryRows('id,started_at,ended_at');
      const ids = selectedRows.map(journey => journey.id);
      if (!ids.length) {
        preview.close();
        reportStatus.textContent = tr('reports.empty');
        return;
      }
      const byId = new Map();
      for (let offset = 0; offset < ids.length; offset += 200) {
        const batch = await rpc('journey_selected_report_rows', { p_ids: ids.slice(offset, offset + 200) });
        for (const row of batch) byId.set(row.journey.id, row);
      }
      if (byId.size !== ids.length) {
        preview.close();
        reportStatus.textContent = tr('list.pdfUnavailable');
        return;
      }
      const loadExpenses = ({ journey, cutoff_at }) => allRows(() => supabase.from('journey_expenses')
        .select('recorded_at,expense_type,description,country,quantity_liters,amount,currency,payment_method,approved_at,approved_by_name,approval_decision,compensated_amount')
        .eq('journey_id', journey.id).lte('recorded_at', cutoff_at)
        .order('recorded_at', { ascending: true }).order('id', { ascending: true }));
      const reportRows = ids.map(id => byId.get(id));
      const warningMarkup = await prepareDriverWarningMarkup(reportRows.map(row => row.journey));
      if (!preview.closed) printJourneyReports(reportRows, loadExpenses, preview, fields, warningMarkup);
      reportStatus.textContent = '';
    } catch (error) {
      preview.close();
      reportStatus.textContent = tr(databaseErrorKey(error) || 'reports.loadError');
    } finally {
      pdfBusy = false;
      updatePrintButtons();
    }
  }

  printSelected.addEventListener('click', () => chooseExportFields(journeyPdfFields, printReports));

  async function exportAccounting(pdf, columns) {
    if (!canManageReports || (pdf ? accountingPdf : accountingCsv).disabled) return;
    const preview = pdf ? window.open('', '_blank') : null;
    if (pdf && !preview) {
      reportStatus.textContent = tr('reports.popup');
      return;
    }
    if (preview) preview.opener = null;
    accountingBusy = true;
    updatePrintButtons();
    reportStatus.textContent = tr('loading');
    try {
      const selectedRows = await exportHistoryRows('id,started_at,ended_at', true);
      const ids = selectedRows.map(journey => journey.id);
      if (!ids.length) {
        preview?.close();
        reportStatus.textContent = tr('reports.empty');
        return;
      }
      const rows = await allRows(() => supabase.rpc('journey_accounting_rows', { p_ids: ids }));
      if (preview) {
        const warningMarkup = await prepareDriverWarningMarkup(rows.map(row => row.journey));
        if (preview.closed) return;
        preview.document.open();
        preview.document.write(accountingPdfHtml(rows, columns, warningMarkup));
        preview.document.close();
      } else downloadAccountingCsv(rows, columns);
      reportStatus.textContent = '';
    } catch (error) {
      preview?.close();
      reportStatus.textContent = tr(databaseErrorKey(error) || 'reports.loadError');
    } finally {
      accountingBusy = false;
      updatePrintButtons();
    }
  }

  for (const [button, pdf] of [[accountingPdf, true], [accountingCsv, false]]) {
    button.addEventListener('click', () => chooseExportFields(
      accountingColumns.map((label, index) => [index, label]).filter(([index]) => !payrollColumns.includes(index)),
      columns => exportAccounting(pdf, columns), defaultAccountingColumns
    ));
  }

  function approvalDescription(entry) {
    const details = [];
    if (entry.approval_decision === 'do_not_compensate') {
      details.push(tr('approval.doNotCompensate'));
    } else {
      const compensated = entry.compensated_amount ?? entry.amount;
      details.push(tr('approval.compensate') + ' ' + money(compensated, entry.currency));
      const remainder = compensationRemainder(entry.amount, compensated);
      if (remainder > 0) details.push(driverShare(remainder, entry.currency));
    }
    return [...details, entry.approved_by_name, date.format(new Date(entry.approved_at))].join(' · ');
  }

  function driverShare(amount, currency) {
    return tr('approval.driverShare') + ' ' + money(amount, currency);
  }

  function appendExpenseDocuments(container, entry) {
    if (!entry.document_photo_paths?.length) return;
    const links = makeElement('div', '', 'mt-2 flex flex-wrap gap-2');
    const message = makeElement('p', '', 'text-sm text-red-300');
    message.setAttribute('role', 'status');
    message.hidden = true;
    entry.document_photo_paths.forEach((path, index) => {
      const button = makeElement('button', tr('expenseDocuments.open').replace('{number}', index + 1), 'journey-secondary');
      button.type = 'button';
      button.addEventListener('click', async () => {
        message.hidden = true;
        button.disabled = true;
        const preview = window.open('', '_blank');
        try {
          if (!preview) throw new Error('Popup blocked');
          preview.opener = null;
          const { data, error } = await supabase.storage.from(EXPENSE_DOCUMENT_BUCKET).createSignedUrl(path, 60);
          if (error) throw error;
          preview.location.replace(data.signedUrl);
        } catch {
          preview?.close();
          message.textContent = tr('expenseDocuments.openError');
          message.hidden = false;
        } finally {
          button.disabled = false;
        }
      });
      links.append(button);
    });
    container.append(links, message);
  }

  function showMailState(row, state, sentAt) {
    if (!row) return;
    row.status.textContent = tr('managerMail.' + state) + (sentAt ? ' · ' + date.format(new Date(sentAt)) : '');
    if (row.button) row.button.disabled = state === 'queued' || state === 'sent';
  }

  async function loadMailStates(current, version, resolved) {
    const ids = [...current.keys()];
    let decisionChanged = false;
    for (let offset = 0; offset < ids.length; offset += 200) {
      const states = await rpc('journey_expense_mail_status', { p_ids: ids.slice(offset, offset + 200) });
      if (version !== approvalRequest || !root.isConnected) return false;
      for (const { expense_id, state, sent_at, resolved: isResolved } of states) {
        showMailState(current.get(expense_id), state, sent_at);
        decisionChanged ||= isResolved !== resolved;
      }
    }
    return decisionChanged;
  }

  function addManagerMailControls(entry, resolved, detail, actions, mailStatus) {
    const status = makeElement('p', '', 'mt-2 text-sm text-slate-300');
    status.setAttribute('role', 'status');
    detail.append(status);
    const row = { status };
    mailStatus.set(entry.id, row);
    if (resolved) return;

    const trigger = makeElement('button', tr('managerMail.send'), 'journey-secondary');
    trigger.type = 'button';
    const form = makeElement('form', '', 'mt-2 flex flex-wrap items-end gap-2');
    form.hidden = true;
    const label = makeElement('label', '', 'journey-field');
    const manager = document.createElement('select');
    manager.required = true;
    label.append(makeElement('span', tr('managerMail.manager')), manager);
    const send = makeElement('button', tr('managerMail.send'), 'journey-primary');
    send.type = 'submit';
    const cancel = makeElement('button', tr('approval.cancelEdit'), 'journey-secondary');
    cancel.type = 'button';
    form.append(label, send, cancel);
    detail.append(form);
    actions.append(trigger);
    row.button = trigger;

    trigger.addEventListener('click', async () => {
      trigger.disabled = true;
      try {
        const { managers, preferred } = await rpc('journey_expense_mail_options', { p_id: entry.id });
        if (!managers.length) {
          status.textContent = tr('managerMail.noManagers');
          return;
        }
        options(manager, managers.map(item => [item.id, item.name]), 'managerMail.choose');
        if (managers.some(item => item.id === preferred)) manager.value = preferred;
        else if (managers.length === 1) manager.value = managers[0].id;
        form.hidden = false;
        manager.focus();
      } catch {
        status.textContent = tr('managerMail.error');
      } finally {
        trigger.disabled = false;
      }
    });
    cancel.addEventListener('click', () => {
      form.hidden = true;
      trigger.focus();
    });
    form.addEventListener('submit', async event => {
      event.preventDefault();
      form.inert = true;
      try {
        const state = await rpc('journey_send_expense_to_manager', { p_id: entry.id, p_manager_id: manager.value });
        form.hidden = true;
        showMailState(row, state);
      } catch {
        status.textContent = tr('managerMail.error');
      } finally {
        form.inert = false;
      }
    });
  }

  async function loadApprovals(saved = false) {
    const version = ++approvalRequest;
    const resolved = approvalFilter.value === 'resolved';
    reloadApprovals.disabled = true;
    approvalList.replaceChildren();
    approvalStatus.textContent = tr('loading');
    try {
      const rows = await allRows(() => supabase.rpc(resolved ? 'journey_resolved_expenses' : 'journey_pending_expenses'));
      if (version !== approvalRequest) return;
      const mailStatus = new Map();
      const items = rows.map(({ expense: entry, truck_number, driver_name, transport_mode }) => {
        const item = makeElement('li', '', 'flex flex-wrap items-start justify-between gap-3 py-3');
        item.dataset.expenseId = entry.id;
        item.tabIndex = -1;
        const detail = document.createElement('div');
        detail.append(tripDriverTitle(truck_number, driver_name, transport_mode, incidentYear(entry.recorded_at),
          undefined, entry.journey_id));
        detail.append(makeElement('p', [
          tr('types.' + entry.expense_type), money(entry.amount, entry.currency), tr('methods.' + entry.payment_method),
          entry.country && country(entry.country), date.format(new Date(entry.recorded_at))
        ].filter(Boolean).join(' · '), 'text-sm text-slate-300'));
        if (entry.quantity_liters != null) detail.append(makeElement('p', liters(entry.quantity_liters), 'text-sm text-slate-300'));
        if (entry.description) detail.append(makeElement('p', entry.description, 'break-words'));
        if (resolved) detail.append(makeElement('p', approvalDescription(entry), 'text-sm text-slate-300'));
        appendExpenseDocuments(detail, entry);
        const actions = makeElement('div', '', 'flex flex-wrap gap-2');
        const open = makeElement('button', tr(resolved ? 'approval.edit' : 'approval.compensate'),
          resolved ? 'journey-secondary' : 'journey-primary');
        const reject = makeElement('button', tr('approval.doNotCompensate'), 'journey-secondary');
        open.type = reject.type = 'button';
        const editor = makeElement('form', '', 'w-full space-y-2');
        editor.hidden = true;
        const field = makeElement('label', '', 'journey-field');
        const amount = document.createElement('input');
        amount.inputMode = 'decimal';
        amount.placeholder = money(entry.amount, entry.currency);
        field.append(makeElement('span', tr('approval.amount') + ' (' + entry.currency + ')'), amount);
        const share = makeElement('p', '', 'text-sm text-slate-300');
        share.hidden = true;
        share.setAttribute('aria-live', 'polite');
        const errorStatus = makeElement('p', '', 'text-sm text-red-300');
        errorStatus.setAttribute('role', 'alert');
        errorStatus.hidden = true;
        const editorActions = makeElement('div', '', 'flex flex-wrap gap-2');
        const save = makeElement('button', tr('approval.saveCompensation'), 'journey-primary');
        const cancel = makeElement('button', tr('approval.cancelEdit'), 'journey-secondary');
        save.type = 'submit';
        cancel.type = 'button';
        editorActions.append(save, cancel);
        editor.append(field, makeElement('p', tr('approval.defaultAmount'), 'text-sm text-slate-300'), share, errorStatus, editorActions);

        function readAmount() {
          const raw = amount.value.trim();
          if (!raw) return null;
          const value = Number(raw.replace(',', '.'));
          return /^\d+(?:[.,]\d{1,2})?$/.test(raw) && value >= 0.01 && value <= Number(entry.amount) ? value : NaN;
        }

        function showDriverShare() {
          const value = readAmount();
          const remainder = compensationRemainder(entry.amount, value ?? entry.amount);
          share.hidden = !(remainder > 0);
          share.textContent = share.hidden ? '' : driverShare(remainder, entry.currency);
        }

        async function decide(decision, approvedAmount = null) {
          open.disabled = reject.disabled = editor.inert = true;
          approvalStatus.textContent = '';
          try {
            await rpc('journey_decide_expense', {
              p_id: entry.id, p_decision: decision, p_amount: approvedAmount,
              p_expected_approved_at: entry.approved_at
            });
            if (version === approvalRequest) await loadApprovals(true);
            await updateReviewBadges();
            if (selected?.id === entry.journey_id && edit.hidden && adminExpense.hidden) {
              await run(async () => {
                await loadTrip(entry.journey_id);
                setStatus();
              }, loadFailed);
            }
          } catch (error) {
            console.error('Journey expense approval:', error);
            const key = ({
              journey_expense_already_decided: 'approval.alreadyDecided',
              journey_invalid_compensation_amount: 'approval.invalidAmount'
            })[error?.message] || 'approval.saveError';
            if (version === approvalRequest) approvalStatus.textContent = tr(databaseErrorKey(error) || key);
          } finally {
            open.disabled = reject.disabled = editor.inert = false;
          }
        }

        open.addEventListener('click', () => {
          amount.value = entry.compensated_amount == null || Number(entry.compensated_amount) === Number(entry.amount)
            ? '' : new Intl.NumberFormat(locale, {
              useGrouping: false, minimumFractionDigits: 2, maximumFractionDigits: 2
            }).format(entry.compensated_amount);
          errorStatus.hidden = true;
          actions.hidden = true;
          editor.hidden = false;
          showDriverShare();
          amount.focus();
        });
        cancel.addEventListener('click', () => {
          editor.hidden = true;
          actions.hidden = false;
          open.focus();
        });
        amount.addEventListener('input', () => {
          errorStatus.hidden = true;
          showDriverShare();
        });
        editor.addEventListener('submit', event => {
          event.preventDefault();
          const value = readAmount();
          if (Number.isNaN(value)) {
            errorStatus.textContent = tr('approval.invalidAmount');
            errorStatus.hidden = false;
            amount.focus();
            return;
          }
          return decide('compensate', value);
        });
        reject.addEventListener('click', () => decide('do_not_compensate'));
        actions.append(open);
        if (resolved) editorActions.insertBefore(reject, cancel);
        else actions.append(reject);
        addManagerMailControls(entry, resolved, detail, actions, mailStatus);
        item.append(detail, actions, editor);
        return item;
      });
      approvalList.replaceChildren(...items);
      mailRows = mailStatus;
      if (!resolved) setPendingBadge(approvalBadge, items.length);
      approvalStatus.textContent = saved ? tr('approval.saved')
        : items.length ? '' : tr(resolved ? 'approval.emptyResolved' : 'approval.empty');
      try {
        await loadMailStates(mailRows, version, resolved);
      } catch {
        if (version === approvalRequest) mailRows.forEach(row => {
          row.status.textContent = tr('managerMail.statusError');
        });
      }
    } catch (error) {
      if (version === approvalRequest) approvalStatus.textContent = tr(databaseErrorKey(error) || 'approval.loadError');
    } finally {
      if (version === approvalRequest) reloadApprovals.disabled = false;
    }
  }

  approvals.addEventListener('toggle', () => { if (approvals.open && !openingApprovalLink) loadApprovals(); });
  approvalFilter.addEventListener('change', () => loadApprovals());
  reloadApprovals.addEventListener('click', () => loadApprovals());

  function setPendingBadge(badge, count) {
    badge.hidden = !count;
    badge.textContent = count ? tr('list.pendingBadge').replace('{count}', count) : '';
  }

  async function updateReviewBadges() {
    try {
      const current = await rpc('journey_pending_review_counts');
      if (!root.isConnected) return;
      if (canReviewStartDates) setPendingBadge(startReviewBadge, current.startDates);
      if (!approvals.hidden) setPendingBadge(approvalBadge, current.expenses);
      if (canManageReports) {
        const badge = find('PendingAccidentFineBadge');
        const count = current.accidentFines;
        const text = count == null ? '' : tr('claims.pendingAccidents').replace('{count}', number.format(count));
        if (badge.textContent !== text) badge.textContent = text;
        badge.hidden = count == null;
        const payrollBadge = find('PayrollReady');
        payrollBadge.hidden = !current.payrollReady;
        payrollBadge.textContent = current.payrollReady ? '❗ (' + number.format(current.payrollReady) + ')' : '';
      }
      return current;
    } catch (error) {
      if (databaseErrorKey(error) !== 'databaseUnavailable') console.warn('Journey review counts:', error);
    }
  }

  async function watchReviewChanges() {
    if (!root.isConnected) return;
    try {
      if (document.hidden) return;
      if (!isEditingTrip() && selected && pendingExpenseIds.size && adminExpense.hidden && !busy) {
        const trip = selected;
        const expenses = await loadTripExpenses(trip.id);
        if (root.isConnected && selected === trip && adminExpense.hidden && !busy && !isEditingTrip() &&
          expenses.some(entry => pendingExpenseIds.has(entry.id) && entry.approved_at)) {
          renderTripExpenses(trip, expenses, selectedCrew);
        }
      }
      if (approvals.hidden && !canReviewStartDates) return;
      const current = await updateReviewBadges();
      if (!current || isEditingTrip()) return;
      const previous = pendingCounts;
      const startChanged = previous && current.startDates !== previous.startDates;
      const countChanged = current.expenses !== previous?.expenses;
      if (startReviews.open && startChanged && !reloadStartReviews.disabled && !busy) await loadStartReviews();
      let decisionChanged = false;
      if (approvals.open && !reloadApprovals.disabled) {
        decisionChanged = await loadMailStates(mailRows, approvalRequest, approvalFilter.value === 'resolved');
        if ((countChanged || decisionChanged) && !isEditingTrip() &&
          !approvalList.querySelector('form:not([hidden])')) {
          await loadApprovals();
        }
      }
      if (!isEditingTrip() && !approvalList.querySelector('form:not([hidden])')) pendingCounts = current;
    } catch (error) {
      console.warn('Journey review refresh:', error);
    } finally {
      if (root.isConnected) setTimeout(watchReviewChanges, 15000);
    }
  }

  async function openLinkedApproval() {
    if (!linkedExpenseId || approvals.hidden) return;
    openingApprovalLink = true;
    approvals.open = true;
    approvalFilter.value = 'pending';
    const linkedRow = () => [...approvalList.children].find(item => item.dataset.expenseId === linkedExpenseId);
    try {
      await loadApprovals();
      if (!linkedRow()) {
        approvalFilter.value = 'resolved';
        await loadApprovals();
      }
      const row = linkedRow();
      if (row) {
        row.classList.add('bg-slate-800');
        row.scrollIntoView({ block: 'center' });
        row.focus({ preventScroll: true });
      } else {
        approvals.scrollIntoView({ block: 'start' });
        if (!reloadApprovals.disabled) approvalStatus.textContent = tr('managerMail.linkUnavailable');
      }
    } finally {
      openingApprovalLink = false;
    }
  }

  async function loadStartReviews() {
    if (!canReviewStartDates) return;
    const version = ++startReviewRequest;
    reloadStartReviews.disabled = true;
    startReviewStatus.textContent = tr('loading');
    try {
      const rows = await allRows(() => supabase.rpc('journey_pending_start_dates'));
      if (version !== startReviewRequest) return;
      setPendingBadge(startReviewBadge, rows.length);
      startReviewList.replaceChildren(...rows.map(trip => {
        const item = makeElement('li', '', 'flex flex-wrap justify-between gap-2 py-3');
        const detail = makeElement('div', '', '');
        detail.append(
          tripDriverTitle(trip.truck_number, trip.driver_name, trip.transport_mode, incidentYear(), trip.driver_id, trip.id),
          makeElement('p', [tr('startDates.' + trip.start_basis), trip.start_requested_date, km(trip.start_odometer)].join(' · '),
            'text-sm text-slate-300')
        );
        const actions = makeElement('div', '', 'flex flex-wrap gap-2');
        for (const action of ['approve', 'reject']) {
          const button = makeElement('button', tr('startDates.' + action), action === 'approve' ? 'journey-primary' : 'journey-secondary');
          button.type = 'button';
          button.addEventListener('click', () => saveStartDateDecision(trip, action));
          actions.append(button);
        }
        item.append(detail, actions);
        return item;
      }));
      startReviewStatus.textContent = rows.length ? '' : tr('startDates.empty');
    } catch (error) {
      if (version === startReviewRequest) startReviewStatus.textContent = tr(databaseErrorKey(error) || 'loadError');
    } finally {
      if (version === startReviewRequest) reloadStartReviews.disabled = false;
    }
  }

  function saveStartDateDecision(trip, action, value = null) {
    if (!canReviewStartDates) return;
    return run(async () => {
      await rpc('journey_decide_start_date', {
        p_id: trip.id, p_expected: trip.started_at, p_expected_status: trip.start_date_status,
        p_action: action, p_date: value
      });
      await refresh(selected?.id);
      if (startReviews.open) await loadStartReviews();
      await updateReviewBadges();
      setStatus('startDates.saved');
    }, mutationFailed);
  }

  startReviews.addEventListener('toggle', () => { if (startReviews.open) return loadStartReviews(); });
  reloadStartReviews.addEventListener('click', loadStartReviews);
  editStartDate.addEventListener('click', () => {
    if (!canEditTrip(selected) || busy) return;
    correctedDate.value = localTime(selected.started_at).slice(0, 10);
    startDateCorrection.hidden = false;
    correctedDate.focus();
  });
  find('CancelStartDate').addEventListener('click', () => {
    startDateCorrection.hidden = true;
    editStartDate.focus();
  });
  startDateCorrection.addEventListener('submit', event => {
    event.preventDefault();
    if (canEditTrip(selected) && correctedDate.value) return saveStartDateDecision(selected, 'correct', correctedDate.value);
  });
  refreshStartDecision.addEventListener('click', () => {
    if (!selected) return;
    return run(async () => {
      await refresh(selected.id);
      setStatus();
    }, loadFailed);
  });

  async function run(action, onError) {
    if (busy) return;
    busy = true;
    retry.hidden = true;
    retry.disabled = true;
    history.inert = true;
    start.inert = true;
    finish.inert = true;
    expense.inert = true;
    adminExpense.inert = true;
    incidents.inert = true;
    startDateCorrection.inert = true;
    startReviewList.inert = true;
    edit.inert = true;
    editButton.disabled = true;
    setStatus('loading');
    try {
      await action();
    } catch (error) {
      console.error('Journey sheet:', error);
      onError(error);
    } finally {
      start.inert = false;
      finish.inert = false;
      expense.inert = false;
      adminExpense.inert = false;
      incidents.inert = false;
      startDateCorrection.inert = false;
      startReviewList.inert = false;
      edit.inert = false;
      editButton.disabled = false;
      history.inert = false;
      retry.disabled = false;
      busy = false;
    }
  }

  function closeIncidentEditor() {
    incidents.hidden = true;
    dossier.clearPreview();
    editIncidents.setAttribute('aria-expanded', 'false');
  }

  function canEditTrip(journey) {
    return Boolean(journey && (isAdmin || (instructorFleet && journey.journey_report_editable === true)));
  }

  function journeyReportStatus(journey) {
    if (!journey.ended_at) return 'active';
    return journey.report_approved_at ? 'approved' : 'unapproved';
  }

  function isAssigned(journey) {
    return journey && (journey.journey_assigned === true || journey.driver_id === user.id);
  }

  function resetBonuses() {
    savedBonuses = undefined;
    bonusFields.disabled = true;
    saveBonuses.disabled = true;
    bonusTotal.textContent = '';
    bonusAppliedEco.textContent = '';
    bonusStatus.textContent = '';
  }

  function enteredBonuses() {
    const fields = bonusForm.elements;
    return {
      eco_daily: fields.eco_daily.value === '' ? null : fields.eco_daily.valueAsNumber,
      distance_bonus: fields.distance_bonus.value === '' ? null : fields.distance_bonus.valueAsNumber,
      incentive_bonus: fields.incentive_bonus.valueAsNumber,
      manager_bonus: fields.manager_bonus.valueAsNumber
    };
  }

  function hasUnsavedBonuses() {
    const values = enteredBonuses();
    return BONUS_FIELDS.some(key => values[key] !== (savedBonuses[key] == null ? null : Number(savedBonuses[key])));
  }

  function updateBonusPreview() {
    if (!selected || !savedBonuses) return;
    const values = enteredBonuses();
    const valid = Object.values(values).every(value => value === null || Number.isFinite(value));
    const bonus = calculateJourneyBonuses(selected, values);
    bonusForm.elements.distance_bonus.placeholder = calculateJourneyBonuses(selected, { distance_bonus: null }).distance;
    bonusAppliedEco.textContent = valid && bonus.daily != null ? money(bonus.eco, 'EUR') : '—';
    bonusTotal.textContent = valid ? money(bonus.total, 'EUR') : '—';
  }

  function renderBonusReadings(journey) {
    const readings = find('BonusReadings');
    readings.hidden = !journey.ended_at;
    const bonus = calculateJourneyBonuses(journey);
    readings.replaceChildren(...[
      ['accounting.ecoTotal', bonus.daily == null ? '—' : money(bonus.eco, 'EUR')],
      ['accounting.manager', money(bonus.manager, 'EUR')],
      ['accounting.distance', money(bonus.distance, 'EUR')]
    ].map(([label, amount]) => {
      const field = document.createElement('div');
      field.append(makeElement('dt', tr(label), 'text-sm text-slate-300'), makeElement('dd', amount, 'font-medium'));
      return field;
    }));
  }

  bonusesPanel.addEventListener('toggle', async () => {
    if (!bonusesPanel.open || !canEditTrip(selected)) return;
    resetBonuses();
    const id = selected.id;
    bonusStatus.textContent = tr('loading');
    try {
      const values = await rpc('journey_read_bonuses', { p_id: id });
      if (selected?.id !== id || !bonusesPanel.open) return;
      savedBonuses = values;
      for (const key of BONUS_FIELDS) bonusForm.elements[key].value = values[key] ?? '';
      bonusForm.elements.eco_daily.placeholder = automaticEcoDailyRate(selected) ?? '';
      bonusFields.disabled = saveBonuses.disabled = false;
      bonusStatus.textContent = '';
      updateBonusPreview();
    } catch (error) {
      if (selected?.id === id) bonusStatus.textContent = tr(databaseErrorKey(error) || 'loadError');
    }
  });
  bonusForm.addEventListener('input', updateBonusPreview);
  bonusForm.addEventListener('submit', async event => {
    event.preventDefault();
    if (!canEditTrip(selected) || !savedBonuses || bonusFields.disabled || !bonusForm.checkValidity()) return;
    const id = selected.id;
    const values = enteredBonuses();
    savingBonuses.add(id);
    bonusFields.disabled = saveBonuses.disabled = true;
    try {
      await rpc('journey_save_bonuses', { p_id: id, p_expected: savedBonuses, p_bonuses: values });
      if (selected?.id !== id) return;
      savedBonuses = values;
      selected.journey_bonus_summary = {
        eco_daily: values.eco_daily,
        distance_bonus: values.distance_bonus,
        incentive_bonus: values.incentive_bonus,
        manager_bonus: values.manager_bonus
      };
      renderBonusReadings(selected);
      renderHistory();
      bonusStatus.textContent = tr('accounting.saved');
    } catch (error) {
      if (selected?.id === id) bonusStatus.textContent = tr(databaseErrorKey(error)
        || (error?.message === 'journey_edit_conflict' ? 'concurrentUpdate' : 'saveError'));
    } finally {
      savingBonuses.delete(id);
      if (selected?.id === id && savedBonuses) bonusFields.disabled = saveBonuses.disabled = false;
    }
  });

  let auditRequest = 0;
  async function renderToyotaAudits(journey) {
    const request = ++auditRequest;
    const panel = find('ToyotaAudits');
    const list = panel.querySelector('ul');
    panel.hidden = true;
    list.replaceChildren();
    if (!journey || (journey.transport_mode || journey.journey_report_fleet || mode) !== 'car_transporter') return;
    try {
      const events = await rpc('journey_trip_toyota_audits', { p_journey_id: journey.id });
      if (request !== auditRequest || !events.length) return;
      for (const event of events) {
        const label = [event.date, tr('toyotaAudits.' + event.kind), event.place, event.comment].filter(Boolean).join(' · ');
        list.append(makeElement('li', label, 'py-1'));
      }
    } catch {
      if (request !== auditRequest) return;
      list.append(makeElement('li', tr('toyotaAudits.loadFailed')));
    }
    panel.hidden = false;
  }

  function renderTripSummary(journey) {
    summarySection.hidden = !journey;
    editIncidents.hidden = !canEditTrip(journey);
    closeIncidentEditor();
    dossier.loadSummary(journey);
    if (!journey) return;
    const days = journeyWorkDays(journey.started_at, journey.ended_at ?? Date.now());
    const { distance, eco } = journey.ended_at ? reportResults({ journey }) : {};
    find('WorkDays').textContent = days == null ? '—' : number.format(days);
    find('SummaryDistance').textContent = distance == null ? '—' : km(distance);
    find('SummaryEco').textContent = eco == null ? '—' : number.format(eco);
    for (const [column, id] of INCIDENT_FIELDS) {
      find(id).textContent = journey[column] == null ? '—' : number.format(journey[column]);
    }
    find('FuelStolenSummary').hidden = !(journey.fuel_theft_count > 0);
    find('FuelStolenValue').textContent = journey.fuel_stolen_liters == null
      ? '—' : number.format(journey.fuel_stolen_liters);
  }

  function updateStolenFuelField() {
    const hasTheft = incidentInputs.fuel_theft_count.valueAsNumber > 0;
    find('FuelStolenField').hidden = !hasTheft;
    incidentInputs.fuel_stolen_liters.disabled = !hasTheft;
    incidentInputs.fuel_stolen_liters.required = hasTheft;
  }

  incidentInputs.fuel_theft_count.addEventListener('input', updateStolenFuelField);
  for (const [column] of INCIDENT_FIELDS) incidentInputs[column].addEventListener('input', dossier.updatePreview);
  editIncidents.addEventListener('click', () => {
    if (!canEditTrip(selected)) return;
    for (const [column] of INCIDENT_FIELDS) incidentInputs[column].value = selected[column];
    incidentInputs.fuel_stolen_liters.value = selected.fuel_stolen_liters ?? '';
    updateStolenFuelField();
    incidents.hidden = false;
    editIncidents.setAttribute('aria-expanded', 'true');
    void dossier.loadPreview(selected);
    incidentInputs.fuel_theft_count.focus();
  });
  find('CancelIncidents').addEventListener('click', () => {
    closeIncidentEditor();
    editIncidents.focus();
  });
  incidents.addEventListener('submit', event => {
    event.preventDefault();
    if (!canEditTrip(selected)) return;
    const journey = selected;
    const counts = INCIDENT_FIELDS.map(([column]) => [column, incidentInputs[column].valueAsNumber]);
    if (counts.some(([, count]) => !Number.isInteger(count) || count < 0 || count > 2147483647)) {
      setStatus('summaryFields.invalid', true);
      return;
    }
    const expected = Object.fromEntries(counts.map(([column]) => [column, journey[column]]));
    const values = Object.fromEntries(counts.map(([column, count]) => ['p_' + column, count]));
    const stolenFuel = incidentInputs.fuel_stolen_liters;
    if (values.p_fuel_theft_count > 0 && (!(stolenFuel.valueAsNumber > 0) || !stolenFuel.checkValidity())) {
      setStatus('summaryFields.invalidStolenFuel', true);
      return;
    }
    expected.fuel_stolen_liters = journey.fuel_stolen_liters ?? null;
    values.p_fuel_stolen_liters = values.p_fuel_theft_count > 0 ? stolenFuel.valueAsNumber : null;
    const manual = dossier.manualChanges();
    if (!manual) return;
    return run(async () => {
      await rpc('journey_save_incidents_with_details', { p_id: journey.id, p_expected: expected, ...values, ...manual });
      void updateReviewBadges();
      driverWarnings.refresh();
      const report = dossier.open({ journeyId: journey.id, year: tripYear(journey) }, editIncidents);
      try {
        await refresh(journey.id);
      } catch (error) {
        await report;
        loadFailed(error);
        return;
      }
      await report;
      setStatus('summaryFields.saved');
      if (!dossier.isOpen()) editIncidents.focus();
    }, mutationFailed);
  });

  function renderTrip(journey, expenses, crew = []) {
    closeEdit();
    closeAdminExpenseEditor();
    if (selected?.id !== journey?.id) {
      finishFields.fuelEntry.value = (journey?.transport_mode || journey?.journey_report_fleet || mode) === 'truck'
        ? 'total' : 'split';
    }
    selected = journey;
    renderClaims(journey);
    selectedCrew = crew;
    pendingExpenseIds.clear();
    bonusesPanel.open = false;
    bonusesPanel.hidden = !crewAvailable || !canEditTrip(journey);
    resetBonuses();
    const open = journey && !journey.ended_at;
    const ownOpen = open && isAssigned(journey);
    const canClose = open && (journey.driver_id === user.id || (crewAvailable && canEditTrip(journey)));
    const finishBlocker = Date.parse(journey?.started_at) > Date.now() ? 'startDates.future' : '';
    const mayClose = canClose && !finishBlocker;
    shortcuts.hidden = !journey;
    reportApprovalActions.hidden = !canEditTrip(journey) || !journey.ended_at || Boolean(journey.report_approved_at);
    goToFinish.hidden = !canClose && !journey?.ended_at;
    goToFinish.disabled = Boolean(canClose && finishBlocker);
    goToFinish.setAttribute('aria-controls', journey?.ended_at
      ? (canEditTrip(journey) ? 'journeyEdit' : 'journeyDetails')
      : 'journeyFinish');
    finishUnavailable.hidden = !canClose || !finishBlocker;
    finishUnavailable.textContent = finishUnavailable.hidden ? '' : tr(finishBlocker);
    renderTripSummary(journey);
    void renderToyotaAudits(journey);
    find('Details').hidden = !journey;
    expensesSection.hidden = !journey;
    expense.hidden = !ownOpen;
    updateExpenseFields();
    finish.hidden = !mayClose;
    const endTime = finishFields.endTime;
    find('FinishDate').hidden = endTime.disabled = !mayClose || !canEditTrip(journey);
    if (!endTime.disabled) {
      endTime.min = localTime(journey.started_at);
      if (endTime.dataset.journey !== journey.id || !endTime.value) {
        endTime.value = reportSaturday(journey.started_at);
        endTime.dataset.journey = journey.id;
      }
    }
    updateFinishFuel();
    renderStartFuelReview(journey);
    void loadVehicleTankCapacity(journey);
    void showFullTankComparison(journey);
    refreshStartDecision.hidden = !journey || !(canClose || isAssigned(journey))
      || (journey.start_date_status !== 'pending' && !finishBlocker);
    editStartDate.hidden = !canEditTrip(journey);
    startDateCorrection.hidden = true;
    editButton.hidden = !(isAdmin || canReview) || !journey;
    editButton.textContent = tr(canEditTrip(journey) ? 'admin.edit' : 'review.title');
    start.hidden = !creatingReport && (!canDrive || Boolean(journey || ownActiveJourney()));
    if (!journey) return;

    const fields = [['truck', journey.truck_number], ['driver', journey.driver_name],
      ['fleet', tr('fleetNames.' + (journey.transport_mode || journey.journey_report_fleet || mode))]];
    fields.push(['list.status', tr('reportApproval.' + journeyReportStatus(journey))]);
    if (journey.truck_brand) fields.push(['brand', TRUCK_BRANDS[journey.truck_brand] || journey.truck_brand]);
    const secondCrewMember = crew.find(driver => driver.driver_id !== journey.driver_id);
    const secondDriver = secondCrewMember?.driver_name ?? journey.co_driver_name;
    if (secondDriver) fields.push(['coDriver', secondDriver]);
    if (journey.start_basis && journey.start_basis !== 'regular') {
      fields.push(['startDates.basis', tr('startDates.' + journey.start_basis)]);
    }
    if (['pending', 'rejected', 'corrected'].includes(journey.start_date_status)) {
      const reviewStatus = tr('startDates.' + journey.start_date_status);
      fields.push(['startDates.reviewStatus', journey.start_date_status === 'rejected'
        ? reviewStatus.replace('{date}', localTime(journey.started_at).slice(0, 10))
        : reviewStatus]);
    }
    if (ownOpen && finishBlocker === 'startDates.future') {
      fields.push(['startDates.reviewStatus', tr('startDates.future')]);
    }
    const result = reportResults({ journey, fuel_purchased: journey.journey_fuel_purchased });
    const hasEndReading = Boolean(journey.ended_at || result.progress);
    const readingFields = [['startedAt', date.format(new Date(journey.started_at))]];
    if (hasEndReading) readingFields.push([
      journey.ended_at ? 'endedAt' : 'reports.lastProgress',
      date.format(new Date(journey.ended_at || result.progress.measured_at))
    ]);
    readingFields.push(['startOdometer', journey.start_odometer == null ? '—' : km(journey.start_odometer)]);
    if (hasEndReading) readingFields.push([
      journey.ended_at ? 'endOdometer' : 'reports.progressOdometer',
      result.endOdometer == null ? '—' : km(result.endOdometer)
    ]);
    const fuelFields = [
      ['startFuel', journey.start_fuel == null ? '—' : liters(journey.start_fuel)],
      [result.progress ? 'reports.progressFuel' : 'endFuel', result.endFuel == null ? '—' : liters(result.endFuel)],
      ['fuelPurchased', result.purchased == null ? '—' : liters(result.purchased)],
      ['review.consumed', result.consumed == null ? '—' : liters(result.consumed)]
    ];
    const rateFields = [
      ['reports.board', result.boardRate], ['reports.actualRate', result.actualRate],
      ['reports.rateDifference', result.rateDifference]
    ].map(([label, rate]) => [label, rate == null ? '—' : fuelRate.format(rate)]);
    if (result.eco != null) fields.push(['reports.eco', number.format(result.eco)]);
    find('DetailTitle').textContent = tr(open ? 'activeTrip' : 'closedTrip');
    const renderFields = ([label, value]) => {
      const group = document.createElement('div');
      const description = makeElement('dd', '', 'font-medium break-words');
      if (label === 'driver' || label === 'coDriver') {
        description.append(driverNameLink(value, tripYear(journey),
          label === 'driver' ? journey.driver_id : secondCrewMember?.driver_id,
          { journeyId: journey.id, secondary: label === 'coDriver', warningFleet: journey.transport_mode || journey.journey_report_fleet }));
      } else description.textContent = value;
      group.append(
        makeElement('dt', tr(label), 'text-sm text-slate-300'),
        description
      );
      return group;
    };
    find('Readings').replaceChildren(...fields.map(renderFields));
    renderBonusReadings(journey);
    find('ComparisonReadings').replaceChildren(...readingFields.map(renderFields));
    find('FuelReadings').replaceChildren(...fuelFields.map(renderFields));
    const fuelRates = find('FuelRates');
    fuelRates.hidden = !canSeeFuelRates || !hasEndReading;
    fuelRates.replaceChildren(...(fuelRates.hidden ? [] : rateFields.map(renderFields)));
    find('FinishBrand').hidden = Boolean(journey.truck_brand);
    finishFields.brand.disabled = Boolean(journey.truck_brand);
    const finishMode = journey.transport_mode || journey.journey_report_fleet || mode;
    options(finishFields.brand, FLEET_BRANDS[finishMode].map(brand => [brand, TRUCK_BRANDS[brand]]), 'chooseBrand');
    setupTanks('Finish', finishFields, finishMode, journey.truck_brand || finishFields.brand.value);
    renderTripExpenses(journey, expenses, crew);
  }

  function renderTripExpenses(journey, expenses, crew) {
    pendingExpenseIds = new Set(expenses.filter(entry => requiresDecision(entry) && !entry.approved_at)
      .map(entry => entry.id));
    let fuelMilliliters = 0;
    const personalCents = new Map();
    const pendingCents = new Map();
    const items = expenses.map(entry => {
      if (entry.expense_type === 'fuel') fuelMilliliters += Math.round(entry.quantity_liters * 1000);
      if (entry.payment_method === 'personal' && entry.approval_decision !== 'do_not_compensate') {
        const amounts = entry.approved_at ? personalCents : pendingCents;
        amounts.set(entry.currency, (amounts.get(entry.currency) || 0)
          + Math.round((entry.compensated_amount ?? entry.amount) * 100));
      }
      const item = document.createElement('li');
      item.className = 'flex flex-wrap justify-between gap-x-4 gap-y-1 py-3';
      const detail = document.createElement('div');
      detail.append(makeElement('p', tr('types.' + entry.expense_type), 'font-semibold'));
      if (entry.description) detail.append(makeElement('p', entry.description, 'break-words'));
      if (entry.full_tank != null) detail.append(makeElement('p', entry.full_tank
        ? tr('fullTank.recorded').replace('{odometer}', km(entry.fuel_odometer))
        : tr('fullTank.partial'), 'text-sm text-slate-300'));
      if (entry.full_tank && entry.full_tank_capacity === null) {
        detail.append(makeElement('p', tr('fullTank.capacityPending'), 'text-sm text-amber-300'));
      }
      const payer = crew.find(driver => driver.driver_id === entry.recorded_by);
      if (canReview && payer && crew.length > 1) {
        const owner = makeElement('p', '', 'text-sm text-slate-300');
        owner.append(driverNameLink(payer.driver_name, tripYear(journey), payer.driver_id, { journeyId: journey.id }));
        detail.append(owner);
      }
      detail.append(makeElement('p', [
        tr('methods.' + entry.payment_method), entry.country && country(entry.country), date.format(new Date(entry.recorded_at))
      ].filter(Boolean).join(' · '), 'text-sm text-slate-300'));
      if (requiresDecision(entry)) {
        const status = entry.approved_at ? approvalDescription(entry) : tr('approval.pending');
        const color = !entry.approved_at ? 'text-amber-300'
          : entry.approval_decision === 'do_not_compensate' ? 'text-red-300' : 'text-emerald-300';
        detail.append(makeElement('p', status, 'text-sm ' + color));
      }
      appendExpenseDocuments(detail, entry);
      const totals = document.createElement('div');
      totals.append(makeElement('p', money(entry.amount, entry.currency), 'font-semibold'));
      if (entry.quantity_liters !== null) {
        totals.append(makeElement('p', liters(entry.quantity_liters), 'text-sm text-slate-300'));
      }
      if (canEditTrip(journey)) {
        const button = makeElement('button', tr('admin.editExpense'), 'journey-secondary mt-2');
        button.type = 'button';
        button.addEventListener('click', () => openAdminExpenseEditor(entry, button));
        totals.append(button);
      }
      item.append(detail, totals);
      return item;
    });
    find('EmptyExpenses').hidden = expenses.length > 0;
    find('ExpenseList').replaceChildren(...items);
    find('FuelTotal').textContent = liters(journey.fuel_purchased_override
      ?? journey.journey_fuel_purchased ?? fuelMilliliters / 1000);
    for (const [id, amounts] of [['PersonalTotal', personalCents], ['PendingTotal', pendingCents]]) {
      find(id).textContent = amounts.size
        ? [...amounts.entries()].sort().map(([currency, cents]) => money(cents / 100, currency)).join(' · ')
        : money(0, 'EUR');
    }
  }

  function ownActiveJourney() {
    return activeJourney;
  }

  const historyColumns = [
    ['truck', journey => journey.truck_number],
    ['driver', journey => journey.driver_name],
    ['coDriver', journey => journey.co_driver_name],
    ['list.status', journey => tr('reportApproval.' + journeyReportStatus(journey))],
    ['fleet', journey => tr('fleetNames.' + journey.transport_mode)],
    ['brand', journey => TRUCK_BRANDS[journey.truck_brand] || journey.truck_brand],
    ['startedAt', journey => journey.started_at && localTime(journey.started_at).replace('T', ' ')],
    ['endedAt', journey => journey.ended_at && localTime(journey.ended_at).replace('T', ' ')],
    ['closedAt', journey => journey.closed_at && localTime(journey.closed_at).replace('T', ' ')],
    ['summaryFields.workDays', journey => journeyWorkDays(journey.started_at, journey.ended_at || Date.now())],
    ['summaryFields.distance', journey => {
      const odometer = journey.end_odometer ?? journey.report_progress?.odometer;
      return odometer == null || journey.start_odometer == null ? null : odometer - journey.start_odometer;
    }],
    ['startOdometer', journey => journey.start_odometer],
    ['endOdometer', journey => journey.end_odometer],
    ['startFuel', journey => journey.start_fuel],
    ['endFuel', journey => journey.end_fuel],
    ['fuelPurchased', journey => journey.fuel_purchased_override ?? journey.journey_fuel_purchased],
    ['review.consumed', journey => reportResults({ journey, fuel_purchased: journey.journey_fuel_purchased }).consumed],
    ...(canSeeFuelRates ? [
      ['reports.board', journey => journey.report_board_l100 ?? journey.report_progress?.board_l100],
      ['reports.actualRate', journey => reportResults({ journey, fuel_purchased: journey.journey_fuel_purchased }).actualRate],
      ['reports.rateDifference', journey => reportResults({ journey, fuel_purchased: journey.journey_fuel_purchased }).rateDifference]
    ] : []),
    ['reports.eco', journey => journey.report_eco_score ?? journey.report_progress?.eco_score],
    ['accounting.eco', journey => calculateJourneyBonuses(journey).daily],
    ['startDates.basis', journey => journey.start_basis ? tr('startDates.' + journey.start_basis) : null],
    ['startDates.date', journey => journey.start_requested_date],
    ['startDates.reviewStatus', journey => ['pending', 'rejected', 'corrected'].includes(journey.start_date_status)
      ? tr('list.' + journey.start_date_status) : null],
    ['summaryFields.fuelThefts', journey => journey.fuel_theft_count],
    ['summaryFields.fuelStolenLiters', journey => journey.fuel_stolen_liters],
    ['summaryFields.trafficAccidents', journey => journey.traffic_accident_count],
    ['summaryFields.cargoDefects', journey => journey.cargo_defect_count],
  ];

  function setupHistoryTable() {
    const labels = document.createElement('tr');
    const filters = document.createElement('tr');
    const addHeading = text => {
      const heading = makeElement('th', text, 'bg-slate-900 px-3 py-2 whitespace-nowrap');
      heading.scope = 'col';
      labels.append(heading);
    };
    addHeading(tr('list.actions'));
    filters.append(document.createElement('td'));
    for (const [key] of historyColumns) {
      const label = tr(key);
      addHeading(label);
      const cell = makeElement('td', '', 'px-2 py-2');
      if (key === 'closedAt') {
        filters.append(cell);
        continue;
      }
      const input = document.createElement('input');
      input.type = 'search';
      input.className = 'w-36 rounded border border-slate-600 bg-slate-950 px-2 py-1';
      input.placeholder = tr('list.filter');
      input.setAttribute('aria-label', tr('list.filter') + ' ' + label);
      input.addEventListener('input', () => {
        const term = searchText(input.value).replace(/^−(?=\d)/, '-');
        if (term) historyFilters.set(key, term);
        else historyFilters.delete(key);
        applyHistoryFilters();
      });
      cell.append(input);
      filters.append(cell);
    }
    historyHead.append(labels, filters);
  }

  function displayHistoryValue(value) {
    return typeof value === 'number' ? number.format(value) : String(value ?? '');
  }

  const historyLabels = (keys, prefix) => Object.fromEntries(keys.map(key => [key, tr(prefix + key)]));
  const historyNumberParts = number.formatToParts(1234.5);
  const historyFormat = {
    approval: historyLabels(['active', 'approved', 'unapproved'], 'reportApproval.'),
    fleet: historyLabels(['car_transporter', 'truck', 'null'], 'fleetNames.'),
    brand: TRUCK_BRANDS,
    startBasis: historyLabels(['regular', 'base_departure', 'new_truck'], 'startDates.'),
    startStatus: historyLabels(['pending', 'rejected', 'corrected'], 'list.'),
    decimal: historyNumberParts.find(part => part.type === 'decimal').value,
    group: number.formatToParts(1234567).find(part => part.type === 'group').value
  };

  function getHistoryFilters() {
    const query = searchText(search.value);
    return {
      status: historyFilter.value,
      sort: historySort.value,
      approval: historyApprovalFilter.value,
      misconduct: canManageReports ? historyMisconductFilter.value : 'all',
      from: closedFrom.value || null,
      to: closedTo.value || null,
      search: query,
      truck: truckNumber(query),
      columns: Object.fromEntries(historyFilters)
    };
  }

  let closureAvailable = true;
  async function requestHistoryRows(filters, columns, limit, cursor, options = {}) {
    const sort = closureAvailable ? filters.sort : 'ended_at';
    const sortColumn = sort === 'ended_at' ? 'ended_at' : 'closed_at';
    const request = supabase.rpc('journey_history_page', {
      p_filters: { ...filters, sort },
      p_format: historyFormat,
      p_limit: limit,
      p_before_at: cursor?.[sortColumn] ?? null,
      p_before_id: cursor?.id ?? null,
      p_ids: options.ids ?? null,
      p_closed_only: options.closedOnly ?? false
    }).select(closureAvailable ? columns + ',closed_at' : columns).order(sortColumn, {
      ascending: sort === 'closed_asc', nullsFirst: false
    }).order('id', { ascending: false });
    if (options.signal) request.abortSignal(options.signal);
    const { data, error } = await request;
    if (closureAvailable && ['42703', 'PGRST204'].includes(error?.code)
      && /\bclosed_at\b/i.test(error.message || '') && !options.signal?.aborted) {
      closureAvailable = false;
      historySort.value = 'ended_at';
      historySort.disabled = true;
      return requestHistoryRows(filters, columns, limit, cursor, options);
    }
    if (error) throw error;
    return data;
  }

  async function exportHistoryRows(columns, closedOnly = false) {
    const filters = getHistoryFilters();
    const selectedIds = [...reportSelection.keys()];
    const ids = !allFilteredSelected && selectedIds.length ? selectedIds : null;
    const excludedIds = new Set(allFilteredSelected ? selectedIds : []);
    const rows = [];
    const limit = 200;
    let cursor = null;
    for (;;) {
      const batch = await requestHistoryRows(filters, columns, limit, cursor, { ids, closedOnly });
      rows.push(...batch.filter(row => !excludedIds.has(row.id)));
      if (batch.length < limit) return rows;
      cursor = batch[batch.length - 1];
    }
  }

  async function loadHistory(page = historyPage) {
    clearTimeout(historyTimer);
    historyController?.abort();
    historyController = new AbortController();
    const requestId = ++historyRequest;
    const filters = getHistoryFilters();
    const invalidDates = Boolean(filters.from && filters.to && filters.from > filters.to);
    historyLoading = true;
    reportStatus.textContent = invalidDates ? tr('reports.invalidDates') : tr('loading');
    renderHistory();
    try {
      const rows = invalidDates ? [] : await requestHistoryRows(filters, JOURNEY_HISTORY_COLUMNS,
        historyPageSize + 1, historyCursors[page], { signal: historyController.signal });
      if (requestId !== historyRequest || !root.isConnected) return;
      historyPage = page;
      historyRows = rows.slice(0, historyPageSize);
      historyHasNext = rows.length > historyPageSize;
      historyCursors.length = page + 1;
      if (historyHasNext) historyCursors.push(historyRows[historyRows.length - 1]);
      if (!invalidDates) reportStatus.textContent = closureAvailable ? '' : tr('closureMigration');
    } catch (error) {
      if (requestId !== historyRequest || !root.isConnected) return;
      reportStatus.textContent = tr(databaseErrorKey(error) || 'reports.loadError');
      throw error;
    } finally {
      if (requestId === historyRequest && root.isConnected) {
        historyLoading = false;
        renderHistory();
      }
    }
  }

  function applyHistoryFilters() {
    clearTimeout(historyTimer);
    historyController?.abort();
    historyRequest++;
    historyPage = 0;
    historyRows = [];
    historyCursors = [null];
    historyHasNext = false;
    historyLoading = true;
    allFilteredSelected = false;
    reportSelection.clear();
    reportStatus.textContent = tr('loading');
    renderHistory();
    historyTimer = setTimeout(() => {
      if (root.isConnected) loadHistory(0).catch(loadFailed);
    }, 250);
  }

  function renderHistory() {
    const offset = historyPage * historyPageSize;
    historyBody.replaceChildren(...historyRows.map(journey => {
      const row = makeElement('tr', '', journey.id === selected?.id ? 'bg-slate-800' : '');
      const actions = makeElement('td', '', 'border-t border-slate-700 px-3 py-2 whitespace-nowrap');
      if (canManageReports) {
        const checkbox = document.createElement('input');
        checkbox.type = 'checkbox';
        checkbox.checked = allFilteredSelected !== reportSelection.has(journey.id);
        checkbox.className = 'mr-2 align-middle';
        checkbox.setAttribute('aria-label', tr('list.selectRow') + ' ' + journey.truck_number + ' · ' + journey.driver_name);
        checkbox.addEventListener('change', () => {
          if (checkbox.checked !== allFilteredSelected) reportSelection.set(journey.id, journey);
          else reportSelection.delete(journey.id);
          updatePrintButtons();
        });
        actions.append(checkbox);
      }
      const open = makeElement('button', tr('list.open'), 'journey-secondary');
      open.type = 'button';
      if (journey.id === selected?.id) open.setAttribute('aria-current', 'true');
      open.addEventListener('click', () => openHistoryTrip(journey.id));
      actions.append(open);
      row.append(actions, ...historyColumns.map(([key, value]) => {
        const display = displayHistoryValue(value(journey));
        const cell = makeElement('td', '', 'border-t border-slate-700 px-3 py-2 whitespace-nowrap');
        if (display && (key === 'driver' || key === 'coDriver')) {
          cell.append(driverNameLink(display, tripYear(journey), key === 'driver' ? journey.driver_id : undefined,
            { journeyId: journey.id, secondary: key === 'coDriver', warningFleet: journey.transport_mode }));
        } else cell.textContent = display || '—';
        return cell;
      }));
      return row;
    }));
    historyPrev.disabled = historyLoading || historyPage === 0;
    historyNext.disabled = historyLoading || !historyHasNext;
    historyCount.textContent = historyRows.length ? (offset + 1) + '–' + (offset + historyRows.length)
      : historyLoading ? '' : tr('reports.empty');
    historyLabel.hidden = false;
    newTrip.hidden = !canDrive || Boolean(ownActiveJourney());
    updatePrintButtons();
  }

  function openHistoryTrip(id) {
    if (busy) return;
    if (creatingReport) {
      setCreatingReport(false);
      startRequestId = undefined;
    }
    return run(async () => {
      await loadTrip(id);
      jumpTo(id ? (canManageReports ? find('Details') : summarySection) : start);
      setStatus();
    }, loadFailed);
  }

  newTrip.addEventListener('click', () => openHistoryTrip(''));
  selectVisible.addEventListener('change', () => {
    allFilteredSelected = selectVisible.checked;
    reportSelection.clear();
    renderHistory();
  });
  historyPrev.addEventListener('click', () => loadHistory(historyPage - 1).catch(loadFailed));
  historyNext.addEventListener('click', () => loadHistory(historyPage + 1).catch(loadFailed));
  exportCsv.addEventListener('click', () => {
    if (!canExportHistory) return;
    const conductField = 'incidentHistory.conductWarning';
    const availableColumns = canManageReports ? [...historyColumns, [conductField]] : historyColumns;
    chooseExportFields(availableColumns.map(([key], index) => [index, tr(key)]), async columns => {
      if (historyExporting) return;
      historyExporting = true;
      updatePrintButtons();
      reportStatus.textContent = tr('loading');
      try {
        const rows = await exportHistoryRows(JOURNEY_HISTORY_COLUMNS);
        const selectedColumns = columns.map(index => availableColumns[index]);
        const warnings = selectedColumns.some(([key]) => key === conductField)
          ? await driverWarnings.records(rows.map(tripYear)) : [];
        function conductComment(journey) {
          const records = warnings.filter(record => record.year === tripYear(journey));
          return [[journey.driver_name, journey.driver_id], [journey.co_driver_name]].flatMap(([name, id]) => {
            const comment = name && driverWarnings.lookup(records, name, id)?.conduct_comment;
            return comment ? [name + ' · ' + comment] : [];
          }).join(' | ');
        }
        downloadTableCsv([
          selectedColumns.map(([key]) => tr(key)),
          ...rows.map(journey => selectedColumns.map(([key, value]) => key === conductField
            ? conductComment(journey) : value(journey) ?? ''))
        ], 'keliones-lapai.csv');
        reportStatus.textContent = '';
      } catch (error) {
        reportStatus.textContent = tr(databaseErrorKey(error) || 'reports.loadError');
      } finally {
        historyExporting = false;
        updatePrintButtons();
      }
    });
  });

  function loadTripExpenses(id) {
    return allRows(() => supabase.from('journey_expenses').select('*')
      .eq('journey_id', id).order('recorded_at', { ascending: false }).order('id', { ascending: false }));
  }

  async function readJourney(buildQuery) {
    const read = () => {
      const columns = (crewAvailable ? 'journey_assigned,journey_report_fleet,' : '') + JOURNEY_COLUMNS
        + (instructorFleet ? ',journey_report_editable' : '');
      return buildQuery(supabase.from('journey_sheets').select(columns)).maybeSingle();
    };
    let response = await read();
    if (crewAvailable && databaseErrorKey(response.error) === 'databaseUnavailable') {
      crewAvailable = false;
      response = await read();
      updatePrintButtons();
    }
    if (response.error) throw response.error;
    return response.data;
  }

  function loadActiveJourney() {
    if (!canDrive) return null;
    return readJourney(query => {
      query.is('ended_at', null).order('started_at', { ascending: false }).order('id', { ascending: false }).limit(1);
      return crewAvailable ? query.or(`driver_id.eq.${user.id},journey_assigned.eq.true`)
        : query.eq('driver_id', user.id);
    });
  }

  async function loadTrip(id, useLoadedActive = false) {
    const journey = !id ? null : useLoadedActive && activeJourney?.id === id
      ? activeJourney : await readJourney(query => query.eq('id', id));
    if (!journey) {
      renderTrip(null, []);
      renderHistory();
      return;
    }
    if (!journey.ended_at && isAssigned(journey)) activeJourney = journey;
    const [expenses, crew] = await Promise.all([
      loadTripExpenses(journey.id),
      crewAvailable ? rpc('journey_report_driver_list', { p_id: journey.id }) : []
    ]);
    renderTrip(journey, expenses, crew);
    renderHistory();
  }

  async function refresh(preferredId) {
    const [open] = await Promise.all([loadActiveJourney(), loadHistory(), refreshRating?.()]);
    activeJourney = open;
    await loadTrip(preferredId || activeJourney?.id || '', true);
  }

  function databaseErrorKey(error) {
    if (['42P01', '42703', 'PGRST204', 'PGRST205', 'PGRST202'].includes(error?.code)) return 'databaseUnavailable';
    if (error?.code === '42501') return 'databaseForbidden';
    if (['PGRST301', 'PGRST302', 'PGRST303'].includes(error?.code)) return 'databaseSession';
    if (error?.name === 'TypeError' || /failed to fetch|fetch failed|networkerror|load failed/i.test(error?.message || '')) return 'databaseNetwork';
    return '';
  }

  function codeOf(error) {
    return /^[A-Z0-9]{5,8}$/.test(error?.code || '') ? error.code : '';
  }

  function loadFailed(error) {
    if (canDrive && !selected && !ownActiveJourney()) start.hidden = false;
    setStatus(databaseErrorKey(error) || 'loadError', true, codeOf(error));
    retry.hidden = false;
  }

  function mutationFailed(error) {
    const keys = {
      journey_driver_open: 'driverAlreadyOpen',
      journey_truck_open: 'truckAlreadyOpen',
      journey_closed: 'alreadyClosed',
      journey_invalid_progress: 'reports.invalidProgress',
      journey_invalid_edit: 'admin.invalidEdit',
      journey_invalid_start_date: 'startDates.invalid',
      journey_invalid_crew: 'reportCrew.invalid',
      journey_report_cannot_close: 'reportCrew.cannotClose',
      journey_start_fuel_review_pending: 'fleetFuel.awaitReview',
      journey_report_must_be_closed: 'reportApproval.mustBeClosed',
      journey_start_sunday_required: 'startDates.sunday',
      journey_start_handover_date: 'startDates.handoverDate',
      journey_start_not_new_truck: 'startDates.newTruckRule',
      journey_expense_decision_reset_required: 'admin.resetExpenseDecision',
      journey_invalid_incident_counts: 'summaryFields.invalid',
      journey_invalid_stolen_fuel_liters: 'summaryFields.invalidStolenFuel',
      journey_expense_document_required: 'expenseDocuments.required',
      journey_expense_document_invalid: 'expenseDocuments.invalid',
      journey_expense_manager_required: 'cashManager.invalid',
      journey_linked_truck: 'admin.linkedTruck',
      journey_linked_dates: 'admin.linkedDates',
      journey_edit_conflict: 'concurrentUpdate',
      journey_manual_incident_details_exceed_count: 'incidentHistory.tooManyDetails',
      journey_invalid_full_tank: 'fullTank.invalid',
      journey_tank_capacity_below_purchase: 'fullTank.capacityBelowPurchase',
      journey_calculated_fuel_required: 'concurrentUpdate',
      journey_negative_calculated_fuel: 'fullTank.negative',
      journey_invalid_fleet: 'invalidFleet',
      journey_invalid_fuel: 'invalidFuel'
    };
    setStatus(databaseErrorKey(error) || keys[error?.message] ||
      (error?.code === '23505' ? 'concurrentUpdate' : 'saveError'), true, codeOf(error));
    retry.hidden = false;
  }

  async function loadHandover() {
    clearTimeout(lookupTimer);
    const truck = truckNumber(startFields.truck.value);
    if (!TRUCK_NUMBER_PATTERN.test(truck)) {
      handoverStatus.textContent = tr('invalidTruck');
      return false;
    }
    const version = ++lookupVersion;
    handoverStatus.textContent = tr('loading');
    let handover;
    try {
      [handover] = await rpc('journey_read_calculated_handover', { p_truck: truck, p_mode: mode, p_managed: creatingReport });
    } catch (error) {
      if (version !== lookupVersion) return false;
      resetHandover();
      throw error;
    }
    if (version !== lookupVersion) return false;
    checkedTruck = truck;
    previous = handover || null;
    clearInherited(startFields.odometer);
    if (previous) {
      if (previous.start_odometer != null) {
        startFields.odometer.value = previous.start_odometer;
        startFields.odometer.readOnly = true;
      }
      if (!startFields.brand.value && previous.transport_mode === mode && FLEET_BRANDS[mode].includes(previous.truck_brand)) {
        startFields.brand.value = previous.truck_brand;
      }
    }
    applyStartDateRules();
    applyStartBrand();
    return true;
  }

  function clearStartFuelSummary() {
    startFuelRequest++;
    startFuelSummary.hidden = true;
  }

  async function checkTruck(showFuel = false) {
    if (!root.isConnected || start.hidden || busy) return;
    try {
      if (!await loadHandover() || !showFuel) return;
      const { brand, totalFuel } = startFields;
      const entered = !totalFuel.readOnly && totalFuel.value !== '';
      if (entered && !totalFuel.validity.valid) {
        handoverStatus.textContent = tr('invalidFuel');
        return;
      }
      if (entered && !brand.value) {
        handoverStatus.textContent = tr('chooseBrand');
        return;
      }
      const request = ++startFuelRequest;
      try {
        let total = totalFuel.valueAsNumber;
        if (!entered || mode !== 'truck') {
          const [summary] = await rpc('journey_start_fuel_summary', {
            p_truck: checkedTruck, p_mode: mode, p_brand: brand.value || null,
            p_previous_id: previous?.previous_journey_id ?? null,
            p_left: entered ? totalFuel.valueAsNumber : null,
            p_right: entered ? 0 : null,
            p_managed: creatingReport
          });
          total = summary.total_liters;
        }
        if (request !== startFuelRequest || !root.isConnected) return;
        find('StartFuelCombined').textContent = total == null ? '—' : liters(total);
        find('StartFuelPreviousNote').hidden = entered || total == null;
        startFuelSummary.hidden = false;
      } catch (error) {
        if (request === startFuelRequest) mutationFailed(error);
      }
    } catch (error) {
      if (hasError(error, 'journey_truck_open')) handoverStatus.textContent = tr('truckAlreadyOpen');
      else loadFailed(error);
    }
  }

  function updateExpenseFields() {
    const type = expenseFields.type.value;
    const payment = expenseFields.payment.value;
    expensePayment.hidden = expenseFields.payment.disabled = !type;
    expenseDetails.hidden = expenseDetails.disabled = !type || !payment;
    if (expenseDetails.hidden) return;

    const personal = payment === 'personal';
    const omitAmount = expenseWithoutAmount(type, payment);
    const liquid = expenseHasLiters(type);
    const other = type === 'other';
    const needsManager = Boolean(selected && !expense.hidden && personal && type !== 'fine');
    expenseManager.hidden = !needsManager;
    expenseFields.manager.required = needsManager;
    expenseFields.manager.disabled = !needsManager;
    if (needsManager) void loadExpenseManagers(selected.transport_mode || selected.journey_report_fleet || mode);
    expenseDocuments.hidden = !personal;
    expenseDocumentInput.disabled = expenseDocumentCamera.disabled = expenseDocumentTakePhoto.disabled = !personal;
    find('Liters').hidden = !liquid;
    const fuel = type === 'fuel';
    const full = fuel && expenseFields.fullTank.value === 'yes';
    for (const [id, input, visible] of [
      ['FullTank', expenseFields.fullTank, fuel],
      ['FuelOdometer', expenseFields.fuelOdometer, full]
    ]) {
      find(id).hidden = input.disabled = !visible;
      input.required = visible;
    }
    expenseFields.fuelOdometer.min = selected?.start_odometer ?? 0;
    find('Description').hidden = !other;
    find('ExpenseAmount').hidden = find('ExpenseCurrency').hidden = omitAmount;
    for (const field of [expenseFields.amount, expenseFields.currency]) {
      field.disabled = omitAmount;
      field.required = !omitAmount;
    }
    expenseFields.liters.required = liquid;
    expenseFields.liters.disabled = !liquid;
    updateExpenseCountry(expenseFields);
    expenseFields.description.required = other;
    expenseFields.description.disabled = !other;
  }

  function updateFinishFuel() {
    const total = finishFields.fuelEntry.value === 'total';
    const managed = canEditTrip(selected);
    find('FinishTotalFuel').hidden = !total;
    find('FinishSplitFuel').hidden = total;
    finishFields.totalFuel.disabled = !total;
    finishFields.totalFuel.required = total;
    for (const field of [finishFields.leftFuel, finishFields.rightFuel]) field.disabled = total;
    find('FinishMetrics').hidden = !managed;
    find('FinishEcoField').hidden = finishFields.ecoScore.disabled = !managed;
    finishFields.boardRate.disabled = !managed;
    finishFields.odometer.min = selected?.start_odometer ?? 0;
    find('SaveProgress').hidden = (total && (selected?.transport_mode || selected?.journey_report_fleet || mode) !== 'truck')
      || !isAdmin || selected?.driver_id !== user.id;
  }

  async function loadVehicleTankCapacity(journey) {
    tankCapacityPanel.hidden = !canEditTrip(journey);
    tankCapacityPanel.open = false;
    if (tankCapacityPanel.hidden) return;
    tankCapacityInput.disabled = tankCapacitySave.disabled = true;
    tankCapacityInput.value = tankCapacityValue.textContent = '';
    tankCapacityStatus.textContent = tr('loading');
    try {
      const capacity = await rpc('journey_get_vehicle_tank_capacity', { p_id: journey.id });
      if (journey !== selected) return;
      savedTankCapacity = capacity;
      tankCapacityInput.value = capacity ?? '';
      tankCapacityValue.textContent = capacity == null ? '' : ' · ' + liters(capacity);
      tankCapacityStatus.textContent = '';
      tankCapacityInput.disabled = tankCapacitySave.disabled = false;
    } catch (error) {
      if (journey === selected) tankCapacityStatus.textContent = tr(databaseErrorKey(error) || 'fullTank.capacityLoadError');
    }
  }

  tankCapacityForm.addEventListener('submit', event => {
    event.preventDefault();
    if (tankCapacityPanel.hidden || tankCapacitySave.disabled || !canEditTrip(selected)) return;
    const journeyId = selected.id;
    return run(async () => {
      await rpc('journey_set_vehicle_tank_capacity', {
        p_id: journeyId, p_capacity: tankCapacityInput.valueAsNumber, p_expected: savedTankCapacity
      });
      await loadTrip(journeyId);
      setStatus('fullTank.capacitySaved');
    }, mutationFailed);
  });

  async function showFullTankComparison(journey) {
    const output = find('FullTankComparison');
    output.hidden = true;
    if (!journey?.ended_at || !instructorFleet || !canEditTrip(journey)) return;
    try {
      const data = await rpc('journey_full_tank_comparison', { p_id: journey.id });
      if (journey !== selected || !data) return;
      output.textContent = [
        tr('fleetFuel.afterFull').replace('{km}', km(data.odometer)).replace('{liters}', liters(data.purchased)),
        data.capacity === null ? tr('fullTank.capacityPending') :
          data.calculated == null ? tr('fleetFuel.awaitRate') :
          data.calculated < 0 ? tr('fullTank.negative') : tr('fullTank.calculated').replace('{total}', liters(data.calculated))
      ].join('\n');
      output.hidden = false;
    } catch (error) {
      if (journey !== selected) return;
      output.textContent = tr(databaseErrorKey(error) || 'fleetFuel.loadError');
      output.hidden = false;
    }
  }

  function renderStartFuelReview(journey) {
    const output = find('StartFuelReviewStatus');
    const review = journey?.start_fuel_review;
    output.hidden = !review;
    output.textContent = review ? tr('fleetFuel.' + review.status) : '';
    requestStartFuel.hidden = !journey || Boolean(journey.ended_at || !journey.previous_journey_id
      || !journey.truck_brand || review || journey.driver_id !== user.id);
    requestStartFuel.open = false;
    if (!requestStartFuel.hidden) {
      requestStartFuelForm.reset();
      const inputs = requestStartFuelForm.elements;
      const total = journey.transport_mode === 'truck';
      inputs.totalFuel.closest('label').hidden = inputs.totalFuel.disabled = !total;
      inputs.totalFuel.value = journey.start_fuel ?? '';
      for (const input of [inputs.leftFuel, inputs.rightFuel]) {
        input.closest('label').hidden = input.disabled = total;
      }
      if (!total) setupTanks('Adjust', inputs, journey.transport_mode, journey.truck_brand);
      inputs.leftFuel.value = journey.start_left_reading ?? '';
      inputs.rightFuel.value = journey.start_right_reading ?? '';
    }
  }

  requestStartFuelForm.addEventListener('submit', event => {
    event.preventDefault();
    if (requestStartFuel.hidden || !selected || !requestStartFuelForm.reportValidity()) return;
    const id = selected.id;
    const fields = requestStartFuelForm.elements;
    return run(async () => {
      await rpc('journey_request_start_fuel', { p_id: id,
        p_left: fields.totalFuel.disabled ? fields.leftFuel.valueAsNumber : fields.totalFuel.valueAsNumber,
        p_right: fields.totalFuel.disabled ? fields.rightFuel.valueAsNumber : null });
      await loadTrip(id);
    }, mutationFailed);
  });

  async function loadFuelReviews() {
    fuelReviewStatus.textContent = tr('loading');
    try {
      const rows = await allRows(() => supabase.rpc('journey_pending_start_fuel'));
      fuelReviewList.replaceChildren(...rows.map(row => {
        const item = makeElement('li', '', 'py-3 space-y-2');
        item.append(tripDriverTitle(row.truck_number, row.driver_name, row.transport_mode, incidentYear(), null, row.id));
        const change = row.start_fuel_review;
        item.append(makeElement('p', tr('fleetFuel.difference')
          .replace('{current}', liters(change.baseline)).replace('{requested}', liters(change.total))));
        for (const approved of [true, false]) {
          const button = makeElement('button', tr(approved ? 'fleetFuel.approve' : 'fleetFuel.reject'), 'journey-secondary mr-2');
          button.type = 'button';
          button.addEventListener('click', () => run(async () => {
            await rpc('journey_decide_start_fuel', { p_id: row.id, p_approved: approved });
            if (selected?.id === row.id) await loadTrip(row.id);
            await loadFuelReviews();
          }, mutationFailed));
          item.append(button);
        }
        return item;
      }));
      fuelReviewStatus.textContent = rows.length ? '' : tr('fleetFuel.noReviews');
    } catch (error) {
      fuelReviewStatus.textContent = tr(databaseErrorKey(error) || 'fleetFuel.loadError');
    }
  }

  fuelReviews.addEventListener('toggle', () => { if (fuelReviews.open) return loadFuelReviews(); });
  find('FuelReviewReload').addEventListener('click', loadFuelReviews);

  async function loadExpenseManagers(fleet) {
    if (managerListMode === fleet) return;
    const request = ++managerListRequest;
    managerListMode = fleet;
    options(expenseFields.manager, [], 'cashManager.choose');
    expenseManagerStatus.textContent = tr('loading');
    try {
      const { data, error } = await supabase.from('managers').select('id, full_name')
        .eq('transport_mode', fleet).eq('is_active', true).order('full_name');
      if (request !== managerListRequest) return;
      if (error) throw error;
      options(expenseFields.manager, data.map(manager => [manager.id, manager.full_name]), 'cashManager.choose');
      expenseManagerStatus.textContent = data.length ? '' : tr('cashManager.empty');
    } catch {
      if (request !== managerListRequest) return;
      managerListMode = undefined;
      expenseManagerStatus.textContent = tr('cashManager.loadError');
    }
  }

  function applyStartDateRules() {
    const previousDate = previous?.previous_end_date || '';
    const useHandoverDate = Boolean(previousDate && !creatingReport && startFields.startBasis.value === 'regular');
    const sunday = previousDate ? nextSunday(previousDate) : lastVilniusSunday();
    // A Sunday minimum anchors the seven-day step even without a previous journey.
    startFields.startDate.min = creatingReport ? (previousDate ? sunday : '0001-01-07') : previousDate;
    startFields.startDate.step = creatingReport ? '7' : '1';
    startFields.startDate.readOnly = useHandoverDate;
    if (useHandoverDate || !startDateEdited) {
      startFields.startDate.value = creatingReport ? sunday : previousDate || lastVilniusSunday();
      startDateEdited = false;
    }
    previousEndHint.hidden = !previousDate;
    previousEndHint.textContent = previousDate
      ? tr(useHandoverDate ? 'startDates.regularHandover' : 'startDates.earliestStart').replace('{date}', previousDate)
      : '';
    startFields.odometer.max = !creatingReport && startFields.startBasis.value === 'new_truck' ? 1000 : 2147483647;
  }

  startFields.startDate.addEventListener('input', () => { startDateEdited = true; });
  startFields.startBasis.addEventListener('change', applyStartDateRules);

  function setCreatingReport(enabled) {
    creatingReport = enabled;
    startManager.hidden = mode !== 'truck' || enabled;
    startFields.tripManager.required = !startManager.hidden;
    startFields.tripManager.disabled = startManager.hidden;
    find('StartHeading').textContent = tr(enabled ? 'reportCrew.create' : 'startTitle');
    find('StartSubmit').textContent = tr(enabled ? 'reportCrew.create' : 'start');
    find('StartDriver').hidden = find('StartBasisField').hidden = enabled;
    find('StartCrew').hidden = find('CancelCreateReport').hidden = !enabled;
    coDriverButton.hidden = enabled;
    if (enabled) find('CoDriver').hidden = true;
    startFields.startBasis.disabled = enabled;
    startFields.crewPrimary.disabled = startFields.crewSecondary.disabled = !enabled;
    startFields.crewPrimary.required = enabled;
    startFields.crewPrimarySearch.disabled = !enabled;
    applyStartDateRules();
  }

  let primaryChoices = [];
  const primarySearch = startFields.crewPrimarySearch;
  primarySearch.placeholder = tr('rating.driverSearch');
  primarySearch.addEventListener('keydown', event => {
    if (event.key === 'Enter' || event.key === 'ArrowDown') {
      event.preventDefault();
      const list = startFields.crewPrimary;
      if (list.options.length > 1) {
        if (!list.value) list.selectedIndex = 1;
        list.focus();
      }
    }
  });
  primarySearch.addEventListener('input', () => {
    const terms = searchText(primarySearch.value).split(/\s+/);
    const select = startFields.crewPrimary;
    const selected = select.value;
    const matches = primaryChoices.filter(({ name }) => terms.every(term => name.includes(term)));
    select.replaceChildren(select.options[0], ...matches.map(item => item.option));
    select.value = matches.some(item => item.option.value === selected) ? selected : '';
    select.options[0].textContent = matches.length ? tr('reportCrew.choose') : t('loading_schemes.driver_not_found');
    select.scrollTop = 0;
  });
  setCreatingReport(false);
  find('ManageReports').hidden = !canManageReports;
  find('CreateReport').addEventListener('click', () => {
    if (!canManageReports) return;
    if (!crewAvailable) {
      setStatus('reportCrew.migration', true);
      return;
    }
    return run(async () => {
      const drivers = await allRows(() => supabase.rpc('journey_assignable_drivers', { p_mode: mode }));
      if (!drivers.length) {
        setStatus('reportCrew.noDrivers', true);
        return;
      }
      const choices = drivers.map(driver => [driver.driver_id, driver.driver_name]);
      options(startFields.crewPrimary, choices, 'reportCrew.choose');
      primarySearch.value = '';
      primaryChoices = choices.map(([, name], index) => ({
        name: searchText(name), option: startFields.crewPrimary.options[index + 1]
      }));
      options(startFields.crewSecondary, [['', tr('reportCrew.noSecondary')], ...choices]);
      const year = incidentYear();
      for (const select of [startFields.crewPrimary, startFields.crewSecondary]) {
        for (const option of select.options) {
          if (option.value) driverWarnings.watch(option, option.textContent, year, option.value);
        }
      }
      startFields.crewSecondary.value = '';
      startDateEdited = false;
      startRequestId = undefined;
      startFields.startDate.value = lastVilniusSunday();
      setCreatingReport(true);
      resetHandover();
      await loadTrip('');
      jumpTo(start);
      setStatus();
    }, mutationFailed);
  });
  find('CancelCreateReport').addEventListener('click', () => {
    setCreatingReport(false);
    startRequestId = undefined;
    startDateEdited = false;
    startFields.startDate.value = lastVilniusSunday();
    resetHandover();
    return run(async () => {
      await loadTrip(ownActiveJourney()?.id || '');
      setStatus();
    }, loadFailed);
  });

  function populateExpenseOptions(fields) {
    options(fields.type, EXPENSE_TYPES.map(code => [code, tr('types.' + code)]), 'chooseType');
    options(fields.payment, PAYMENT_METHODS.map(code => [code, tr('methods.' + code)]), 'choosePayment');
    options(fields.currency, CURRENCIES.map(code => [code, code]), 'chooseCurrency');
    options(fields.country, countryOptions, 'chooseCountry');
  }

  const driverName = profile.full_name?.trim() || user.email || user.id;
  find('StartDriverName').replaceChildren(driverWarnings.name(driverName, incidentYear(), user.id));
  if (mode === 'truck' && canDrive) {
    startManager.hidden = false;
    startFields.tripManager.disabled = false;
    startFields.tripManager.required = true;
    options(startFields.tripManager, [], 'managerMail.choose');
    void supabase.from('managers').select('id, full_name').eq('transport_mode', 'truck')
      .or('is_active.eq.true,is_active.is.null').order('full_name').then(({ data, error }) => {
        if (error) return setStatus('managerMail.error', true);
        options(startFields.tripManager, data.map(manager => [manager.id, manager.full_name]), 'managerMail.choose');
      });
  }
  startFields.fleet.value = tr('fleetNames.' + mode);
  options(startFields.brand, brandOptions, 'chooseBrand');
  options(finishFields.brand, brandOptions, 'chooseBrand');
  applyStartBrand();
  startFields.brand.addEventListener('change', applyStartBrand);
  finishFields.brand.addEventListener('change', () => setupTanks('Finish', finishFields,
    selected?.transport_mode || selected?.journey_report_fleet || mode, finishFields.brand.value));
  populateExpenseOptions(expenseFields);
  expenseFields.currency.value = 'EUR';
  updateExpenseFields();
  expenseFields.type.addEventListener('change', () => {
    expenseFields.payment.value = '';
    updateExpenseFields();
  });
  expenseFields.payment.addEventListener('change', updateExpenseFields);
  expenseFields.fullTank.addEventListener('change', updateExpenseFields);
  finishFields.fuelEntry.addEventListener('change', updateFinishFuel);
  startFields.requestFuelCorrection.addEventListener('change', updateStartCorrectionInputs);
  expenseFields.manager.addEventListener('focus', () => {
    if (!expenseManager.hidden) void loadExpenseManagers(selected.transport_mode || selected.journey_report_fleet || mode);
  });

  function closeAdminExpenseEditor() {
    adminExpense.hidden = true;
    adminExpenseStatus.hidden = true;
    editedExpense = undefined;
  }

  function updateExpenseCountry(fields) {
    const omitCountry = fields.payment.value === 'fuel_card';
    fields.country.closest('label').hidden = omitCountry;
    fields.country.disabled = omitCountry;
    fields.country.required = !omitCountry;
  }

  function updateAdminExpenseFields() {
    const liquid = expenseHasLiters(adminExpenseFields.type.value);
    const omitAmount = expenseWithoutAmount(adminExpenseFields.type.value, adminExpenseFields.payment.value);
    find('AdminExpenseLiters').hidden = !liquid;
    adminExpenseFields.liters.required = liquid;
    adminExpenseFields.liters.disabled = !liquid;
    adminExpenseFields.description.required = adminExpenseFields.type.value === 'other';
    adminExpenseFields.amount.required = adminExpenseFields.currency.required = !omitAmount;
    updateExpenseCountry(adminExpenseFields);
  }

  function openAdminExpenseEditor(entry, button) {
    if (!canEditTrip(selected) || busy) return;
    closeEdit();
    adminExpenseFields.type.value = entry.expense_type;
    adminExpenseFields.description.value = entry.description ?? '';
    adminExpenseFields.payment.value = entry.payment_method;
    adminExpenseFields.liters.value = entry.quantity_liters ?? '';
    adminExpenseFields.amount.value = entry.amount ?? '';
    adminExpenseFields.currency.value = entry.currency ?? '';
    adminExpenseFields.country.value = entry.country ?? '';
    adminExpenseFields.recordedAt.value = localTime(entry.recorded_at);
    editedExpense = { entry, button, localRecordedAt: adminExpenseFields.recordedAt.value };
    updateAdminExpenseFields();
    adminExpense.hidden = false;
    jumpTo(adminExpense);
  }

  if (canManageReports) {
    populateExpenseOptions(adminExpenseFields);
    adminExpenseFields.type.addEventListener('change', updateAdminExpenseFields);
    adminExpenseFields.payment.addEventListener('change', updateAdminExpenseFields);
    find('CancelAdminExpense').addEventListener('click', () => {
      const button = editedExpense?.button;
      closeAdminExpenseEditor();
      button?.focus();
    });
    find('DeleteAdminExpense').addEventListener('click', () => {
      if (!editedExpense || !canEditTrip(selected) || busy) return;
      const { entry } = editedExpense;
      const label = [tr('types.' + entry.expense_type), money(entry.amount, entry.currency),
        entry.country && country(entry.country), date.format(new Date(entry.recorded_at))].filter(Boolean).join(' · ');
      if (!window.confirm(tr('admin.deleteExpenseConfirm').replace('{expense}', label))) return;
      return run(async () => {
        const journeyId = await rpc('journey_admin_delete_expense', { p_id: entry.id, p_expected: entry });
        closeAdminExpenseEditor();
        try {
          await loadTrip(journeyId);
        } catch {
          setStatus('admin.expenseDeletedRefreshError', true);
          retry.hidden = false;
          return;
        }
        const followups = [updateReviewBadges()];
        if (approvals.open) followups.push(loadApprovals());
        await Promise.all(followups);
        setStatus('admin.expenseDeleted');
        expensesSection.querySelector('h2')?.focus({ preventScroll: true });
      }, mutationFailed);
    });
    adminExpense.addEventListener('submit', event => {
      event.preventDefault();
      if (!editedExpense || !canEditTrip(selected) || busy) return;
      const { entry, button, localRecordedAt } = editedExpense;
      const fields = adminExpenseFields;
      const values = {
        expense_type: fields.type.value,
        description: fields.description.value.trim() || null,
        payment_method: fields.payment.value,
        quantity_liters: expenseHasLiters(fields.type.value) ? fields.liters.valueAsNumber : null,
        amount: fields.amount.value ? fields.amount.valueAsNumber : null,
        currency: fields.currency.value || null,
        country: fields.country.disabled ? (entry.country ?? null) : fields.country.value
      };
      if ((values.amount == null) !== (values.currency == null)) {
        setStatus('amountAndCurrencyTogether', true);
        return;
      }
      const expected = { approved_at: entry.approved_at, recorded_at: entry.recorded_at };
      const changes = {};
      for (const [key, value] of Object.entries(values)) {
        const old = entry[key] ?? null;
        expected[key] = old;
        if (value !== (typeof value === 'number' && old != null ? Number(old) : old)) changes[key] = value;
      }
      if (fields.recordedAt.value !== localRecordedAt) changes.recorded_at = fields.recordedAt.value;
      if (!Object.keys(changes).length) {
        closeAdminExpenseEditor();
        button.focus();
        return;
      }
      const resetDecision = Boolean(entry.approved_at && EXPENSE_DECISION_FIELDS.some(key => key in changes));
      if (resetDecision && !window.confirm(tr('admin.resetExpenseDecision'))) return;
      return run(async () => {
        const journeyId = await rpc('journey_admin_update_expense', {
          p_id: entry.id, p_expected: expected, p_changes: changes, p_reset_decision: resetDecision
        });
        await loadTrip(journeyId);
        if (approvals.open) await loadApprovals();
        setStatus('admin.expenseSaved');
      }, mutationFailed);
    });
  }

  function showExpenseDocumentError(message = '') {
    expenseDocumentStatus.textContent = message;
    expenseDocumentStatus.hidden = !message;
  }

  function renderExpensePhotoSelection() {
    expenseDocumentList.replaceChildren(...Array.from(expensePhotos, file => {
      const item = makeElement('li', '', 'flex flex-wrap items-center gap-2');
      const remove = makeElement('button', tr('expenseDocuments.remove'), 'journey-secondary');
      remove.type = 'button';
      remove.setAttribute('aria-label', tr('expenseDocuments.remove') + ' ' + file.name);
      remove.addEventListener('click', () => {
        expensePhotos.delete(file);
        renderExpensePhotoSelection();
        expenseDocumentInput.focus();
      });
      item.append(makeElement('span', file.name, 'break-all text-sm'), remove);
      return item;
    }));
  }

  function resetExpenseForm() {
    if (expenseDraft?.uploaded.size) {
      void removeReportPhotos(supabase.storage.from(EXPENSE_DOCUMENT_BUCKET), [...expenseDraft.uploaded.values()]);
    }
    expenseDraft = undefined;
    expensePhotos.clear();
    renderExpensePhotoSelection();
    showExpenseDocumentError();
    expense.reset();
    expenseFields.type.value = '';
    expenseFields.payment.value = '';
    expenseFields.manager.value = '';
    expenseFields.country.value = '';
    expenseFields.currency.value = 'EUR';
    updateExpenseFields();
  }

  expenseDocumentTakePhoto.addEventListener('click', () => expenseDocumentCamera.click());
  function addExpenseDocumentPhotos(event) {
    const input = event.currentTarget;
    let invalidFile;
    for (const file of input.files) {
      if (isReportPhoto(file) && file.size) expensePhotos.add(file);
      else invalidFile ||= file;
    }
    input.value = '';
    renderExpensePhotoSelection();
    showExpenseDocumentError(invalidFile ? t('photoUpload.unsupported').replace('{file}', invalidFile.name) : '');
  }
  expenseDocumentInput.addEventListener('change', addExpenseDocumentPhotos);
  expenseDocumentCamera.addEventListener('change', addExpenseDocumentPhotos);

  coDriverButton.addEventListener('click', () => {
    const field = find('CoDriver');
    field.hidden = !field.hidden;
    coDriverButton.setAttribute('aria-expanded', String(!field.hidden));
    coDriverButton.textContent = tr(field.hidden ? 'addCoDriver' : 'removeCoDriver');
    if (field.hidden) startFields.coDriver.value = '';
    else startFields.coDriver.focus();
  });

  startFields.truck.addEventListener('input', () => {
    const truck = truckNumber(startFields.truck.value);
    if (truck === checkedTruck) return;
    resetHandover();
    if (TRUCK_NUMBER_PATTERN.test(truck)) lookupTimer = setTimeout(checkTruck, 350);
  });
  checkReadings.addEventListener('click', () => checkTruck(true));
  startFields.totalFuel.addEventListener('input', clearStartFuelSummary);
  startFields.truck.addEventListener('change', () => {
    const truck = truckNumber(startFields.truck.value);
    if (TRUCK_NUMBER_PATTERN.test(truck)) startFields.truck.value = truck;
  });
  retry.addEventListener('click', () => run(async () => {
    await refresh();
    setStatus();
  }, loadFailed));

  search.addEventListener('input', applyHistoryFilters);
  for (const filter of [historySort, historyFilter, historyApprovalFilter, historyMisconductFilter, closedFrom, closedTo]) {
    filter.addEventListener('change', applyHistoryFilters);
  }
  editButton.addEventListener('click', () => {
    if (selected && canReview) openEdit();
  });
  find('EditCancel').addEventListener('click', () => {
    closeEdit();
    editButton.focus();
  });
  edit.addEventListener('submit', event => {
    event.preventDefault();
    if (!canEditTrip(selected) || edit.hidden) return;
    const expected = { started_at: selected.started_at, ended_at: selected.ended_at };
    const changes = {};
    const progress = {};
    for (const [key, { input, initial }] of editInputs) {
      const value = input.type === 'number' ? (input.value ? input.valueAsNumber : null) : input.value;
      if (key === 'fleet') {
        expected.transport_mode = selected.transport_mode;
        expected.truck_brand = selected.truck_brand;
        if (input.value !== initial) {
          const [fleetMode, brand] = input.value.split(':');
          changes.transport_mode = fleetMode || null;
          changes.truck_brand = brand || null;
        }
      } else if (key.startsWith('progress.')) {
        if (input.value !== initial) progress[key.slice('progress.'.length)] = value;
      } else {
        expected[key] = selected[key];
        if (input.value !== initial) changes[key] = value;
      }
    }
    if (changes.started_at && !isSunday(changes.started_at.slice(0, 10))) {
      setStatus('reportSunday', true);
      return;
    }
    const updateProgress = Object.keys(progress).length > 0 || Boolean(!selected.ended_at && selected.report_progress
      && ['started_at', 'start_odometer', 'transport_mode', 'truck_brand'].some(key => key in changes));
    if (!Object.keys(changes).length && !updateProgress) {
      closeEdit();
      editButton.focus();
      return;
    }
    return run(async () => {
      const args = { p_id: selected.id, p_expected: expected, p_changes: changes };
      if (updateProgress) {
        expected.report_progress = selected.report_progress;
        args.p_progress = progress;
      }
      const operation = Object.hasOwn(changes, 'fuel_purchased_override')
        ? 'journey_admin_update_with_fuel' : 'journey_admin_update';
      const result = await rpc(operation, args);
      await refresh(result.id);
      setStatus('admin.saved');
    }, mutationFailed);
  });

  if (canManageReports) {
    edit.addEventListener('input', event => {
      if (['truck_number', 'started_at', 'ended_at'].includes(event.target.name)) clearFleetResult();
    });
    fleetUseScore.addEventListener('click', () => {
      editInputs.get('report_eco_score').input.value = fleetScore;
      fleetUseScore.hidden = true;
    });
    fleetUseFuel.addEventListener('click', () => {
      editInputs.get('report_board_l100').input.value = fleetFuelRate;
      fleetUseFuel.hidden = true;
    });
  }
  async function lookupFleet() {
    if (!canReview || !selected) return;
    clearFleetResult();
    const savedPeriod = ['truck_number', 'started_at', 'ended_at'].every(key => {
      const field = editInputs.get(key);
      return !field || field.input.value === field.initial;
    });
    if (!isAdmin && !savedPeriod) {
      fleetStatus.textContent = tr('review.saveBeforeCompare');
      return;
    }
    const request = fleetRequest;
    const truck = truckNumber(editInputs.get('truck_number')?.input.value ?? selected.truck_number);
    const fromAt = editInputs.get('started_at')?.input.value ?? localTime(selected.started_at);
    const tillAt = editInputs.get('ended_at')?.input.value ?? localTime(selected.ended_at ?? Date.now());
    if (!TRUCK_NUMBER_PATTERN.test(truck) || !(Date.parse(fromAt + 'Z') < Date.parse(tillAt + 'Z'))) {
      fleetStatus.textContent = tr('admin.invalidLookup');
      return;
    }
    const from = fromAt.slice(0, 10);
    const till = tillAt.slice(0, 10);
    fleetStatus.textContent = tr('loading');
    fleetLookup.disabled = true;
    try {
      const { data, error } = await supabase.functions.invoke('journey-fleethand', {
        body: isAdmin ? { truck, from, till, fromAt, tillAt } : { journeyId: selected.id }
      });
      if (request !== fleetRequest) return;
      if (error) {
        const result = await error.context?.json?.().catch(() => null);
        if (request === fleetRequest) fleetStatus.textContent = tr('admin.' +
          (['fleetTruckMissing', 'fleetTruckAmbiguous', 'fleetNoData', 'invalidLookup'].includes(result?.code) ? result.code : 'fleetError'));
        return;
      }
      const lines = [data.ecoScore != null
        ? tr('admin.fleetPeriod') + ' ' + from + ' – ' + till + ' · ' + tr('reports.eco') + ' ' + number.format(data.ecoScore)
        : tr('admin.fleetNoEco')];
      if (data.fuelL100 != null) {
        const rateLabel = data.fuelRateSource === 'counter' ? 'admin.fleetCounterRate'
          : data.fuelRateSource === 'period' ? 'admin.fleetExactRate' : 'admin.fleetDailyRate';
        lines.push(tr(rateLabel) + ' · ' + number.format(data.fuelL100) + ' l/100 km');
      }
      const period = data.period;
      if (period && !savedPeriod) {
        lines.push(tr('review.saveBeforeCompare'));
      } else if (period) {
        lines.push(tr('admin.fleetComparison') + ' · ' + fromAt.replace('T', ' ') + ' – ' + tillAt.replace('T', ' '));
        lines.push(fleetComparison('review.odometerStart', selected.start_odometer,
          period.odometerStartKm > 0 ? period.odometerStartKm : null, 'km'));
        lines.push(fleetComparison('review.odometerEnd', selected.end_odometer,
          period.odometerEndKm > 0 ? period.odometerEndKm : null, 'km'));
        lines.push(fleetComparison('review.odometerSpan',
          selected.end_odometer == null ? null : selected.end_odometer - selected.start_odometer, period.odometerSpanKm, 'km'));
        if (period.distanceKm != null) lines.push(tr(period.distanceSource === 'gps'
          ? 'admin.fleetGpsDistance' : 'review.fleetAccumulatedDistance') + ' · ' + km(period.distanceKm));
        lines.push(tr('review.tankBasis'));
        for (const [label, stored, measured] of [
          ['startFuel', selected.start_fuel, period.startFuelLiters],
          ['endFuel', selected.end_fuel, period.endFuelLiters]
        ]) {
          lines.push(tr(label) + ' · ' + tr('review.savedTankTotal') + ' ' + (stored == null ? '—' : liters(stored))
            + ' · ' + tr('review.fleetTankReading') + ' ' + (measured == null ? '—' : liters(measured)));
        }
        if (period.consumedFuelLiters != null) lines.push(tr('review.fleetConsumed') + ' · ' + liters(period.consumedFuelLiters));
      } else {
        const status = data.periodStatus === 'tooLong' ? 'admin.fleetPeriodTooLong'
          : data.periodStatus === 'requestFailed' ? 'admin.fleetPeriodError' : 'admin.fleetPeriodMissing';
        lines.push(tr(status));
      }
      if (data.latestOdometer) {
        const { km: reading, time } = data.latestOdometer;
        const measured = /(?:Z|[+-]\d{2}:?\d{2})$/.test(time) && Number.isFinite(Date.parse(time))
          ? date.format(new Date(time)) : time.replace('T', ' ');
        lines.push(tr('admin.fleetOdometer') + ' ' + km(reading) + ' (' + measured + ')');
      }
      fleetStatus.textContent = lines.join('\n');
      fleetScore = data.ecoScore == null ? null : Number(data.ecoScore.toFixed(2));
      fleetFuelRate = data.fuelL100 == null ? null : Number(data.fuelL100.toFixed(2));
      fleetUseScore.hidden = !editInputs.has('report_eco_score') || fleetScore == null;
      fleetUseFuel.hidden = !editInputs.has('report_board_l100') || fleetFuelRate == null;
    } catch (error) {
      if (request === fleetRequest) fleetStatus.textContent = tr('admin.fleetError');
    } finally {
      if (request === fleetRequest) fleetLookup.disabled = false;
    }
  }
  fleetLookup.addEventListener('click', lookupFleet);

  find('SaveProgress').hidden = !isAdmin;

  start.addEventListener('submit', event => {
    event.preventDefault();
    if (creatingReport ? !canManageReports : !canDrive) return;
    return run(async () => {
      if (checkedTruck !== truckNumber(startFields.truck.value) || !checkedTruck) {
        if (!await loadHandover()) {
          setStatus();
          return;
        }
      }
      const startDate = startFields.startDate.value;
      const basis = startFields.startBasis.value;
      const previousDate = previous?.previous_end_date;
      if ((creatingReport || (basis === 'regular' && !previousDate)) && !isSunday(startDate)) {
        setStatus('startDates.sunday', true);
        return;
      }
      if (!creatingReport && basis === 'new_truck' && (previous || !(startFields.odometer.valueAsNumber >= 0
        && startFields.odometer.valueAsNumber <= 1000))) {
        setStatus('startDates.newTruckRule', true);
        return;
      }
      if (previousDate && (startDate < previousDate || (!creatingReport && basis === 'regular' && startDate !== previousDate))) {
        setStatus('startDates.handoverDate', true);
        return;
      }
      if (!start.checkValidity()) {
        setStatus('invalidStart', true);
        return;
      }
      const crew = [startFields.crewPrimary.value, startFields.crewSecondary.value].filter(Boolean);
      if (creatingReport && (!crew.length || new Set(crew).size !== crew.length)) {
        setStatus('reportCrew.invalid', true);
        return;
      }
      startRequestId ||= crypto.randomUUID();
      // Truck RPCs accept a total in liters when the right reading is null.
      const rightReading = mode === 'truck' ? null : 0;
      const args = {
        p_id: startRequestId, p_truck: checkedTruck,
        p_previous_id: previous?.previous_journey_id || null, p_odometer: startFields.odometer.valueAsNumber,
        p_mode: mode, p_brand: startFields.brand.value,
        p_left: startFields.totalFuel.valueAsNumber,
        p_right: rightReading,
        p_start_date: startDate
      };
      const managed = creatingReport;
      const { correctedTotal } = startFields;
      const correction = !correctedTotal.disabled
        && correctedTotal.valueAsNumber !== startFields.totalFuel.valueAsNumber;
      const result = managed
        ? await rpc('journey_create_report', { ...args, p_driver_ids: crew })
        : await rpc(mode === 'truck' ? 'journey_start_with_manager' : 'journey_start_with_fuel_review', {
          ...args, p_co_driver: startFields.coDriver.value, p_basis: basis,
          ...(mode === 'truck' ? { p_manager_id: startFields.tripManager.value } : {}),
          p_corrected_left: correction ? correctedTotal.valueAsNumber : null,
          p_corrected_right: correction ? rightReading : null
        });
      startRequestId = undefined;
      start.reset();
      setCreatingReport(false);
      if (managed) historyFilter.value = 'active';
      startDateEdited = false;
      startFields.startDate.value = lastVilniusSunday();
      find('CoDriver').hidden = true;
      coDriverButton.setAttribute('aria-expanded', 'false');
      coDriverButton.textContent = tr('addCoDriver');
      startFields.fleet.value = tr('fleetNames.' + mode);
      resetHandover();
      await refresh(result.id);
      if (startReviews.open) await loadStartReviews();
      setStatus(result.start_date_status === 'pending' ? 'startDates.submitted' : 'tripStarted');
    }, error => {
      if (hasError(error, 'journey_handover_changed')) {
        resetHandover();
        setStatus('handoverChanged', true);
      } else {
        mutationFailed(error);
      }
    });
  });

  expense.addEventListener('submit', event => {
    event.preventDefault();
    if (!isAssigned(selected) || selected.ended_at) return;
    const type = expenseFields.type.value;
    const payment = expenseFields.payment.value;
    if (!type || !payment) return;
    const manager = payment === 'personal' && type !== 'fine' ? expenseFields.manager.value : null;
    const omitAmount = expenseWithoutAmount(type, payment);
    const journeyId = selected.id;
    if (type === 'other' && !expenseFields.description.value.trim()) {
      setStatus('descriptionRequired', true);
      expenseFields.description.focus();
      return;
    }
    if (payment === 'personal' && !expensePhotos.size) {
      showExpenseDocumentError(tr('expenseDocuments.required'));
      expenseDocumentInput.focus();
      return;
    }
    return run(async () => {
      showExpenseDocumentError();
      const bucket = supabase.storage.from(EXPENSE_DOCUMENT_BUCKET);
      if (expenseDraft?.journeyId !== journeyId) {
        if (expenseDraft?.uploaded.size) void removeReportPhotos(bucket, [...expenseDraft.uploaded.values()]);
        expenseDraft = { id: crypto.randomUUID(), journeyId, uploaded: new Map() };
      }
      const draft = expenseDraft;
      const selectedFiles = payment === 'personal' ? [...expensePhotos] : [];
      const newFiles = selectedFiles.filter(file => !draft.uploaded.has(file));
      if (newFiles.length) {
        try {
          const rows = await uploadReportPhotos(bucket, newFiles.map(file => ({ category: 'document', file })), file =>
            user.id + '/' + draft.id + '/' + crypto.randomUUID() + '-' + safePhotoName(file));
          newFiles.forEach((file, index) => draft.uploaded.set(file, rows[index]));
        } catch (error) {
          setStatus();
          showExpenseDocumentError(error.message);
          return;
        }
      }

      const args = {
        p_id: draft.id, p_journey_id: journeyId, p_type: type,
        p_description: type === 'other' ? expenseFields.description.value : null,
        p_payment: payment,
        p_liters: expenseHasLiters(type) ? expenseFields.liters.valueAsNumber : null,
        p_amount: omitAmount ? null : expenseFields.amount.valueAsNumber,
        p_currency: omitAmount ? null : expenseFields.currency.value,
        p_country: expenseFields.country.disabled ? null : expenseFields.country.value,
        p_photos: selectedFiles.map(file => draft.uploaded.get(file).file_path),
        ...(manager ? { p_manager_id: manager } : {})
      };
      let saved;
      try {
        if (type === 'fuel') {
          const { p_type, p_description, ...fuelArgs } = args;
          saved = await rpc('journey_add_fuel_expense', {
            ...fuelArgs, p_manager_id: manager || null,
            p_full: expenseFields.fullTank.value === 'yes',
            p_odometer: expenseFields.fuelOdometer.disabled ? null : expenseFields.fuelOdometer.valueAsNumber,
            p_capacity: null
          });
        } else saved = await rpc('journey_add_expense', args);
      } catch (error) {
        if (/^(22|23|42|P0)[0-9A-Z]{3}$/.test(error.code || '') || error.code === 'PGRST202') {
          await removeReportPhotos(bucket, [...draft.uploaded.values()]);
          draft.uploaded.clear();
        }
        throw error;
      }
      const savedPaths = new Set(saved?.document_photo_paths || args.p_photos || []);
      const unused = [...draft.uploaded.values()].filter(row => !savedPaths.has(row.file_path));
      if (unused.length) void removeReportPhotos(bucket, unused);
      expenseDraft = undefined;
      resetExpenseForm();
      await loadTrip(journeyId);
      setStatus('expenseSaved');
    }, mutationFailed);
  });

  finish.addEventListener('submit', event => {
    event.preventDefault();
    const interim = event.submitter === find('SaveProgress');
    const canEditMetrics = canEditTrip(selected);
    const canCloseReport = crewAvailable && canEditMetrics;
    if (!interim && canCloseReport && !closureAvailable) {
      setStatus('closureMigration', true);
      return;
    }
    if (!selected || (!canCloseReport && selected.driver_id !== user.id) || selected.ended_at
      || Date.parse(selected.started_at) > Date.now()
      || (interim ? find('SaveProgress').hidden : !window.confirm(tr('confirmFinish')))) return;
    return run(async () => {
      const total = finishFields.fuelEntry.value === 'total';
      const managedEnd = !interim && !finishFields.endTime.disabled;
      const operation = interim ? 'journey_save_report_progress'
        : managedEnd ? 'journey_finish_report_at' : 'journey_finish_measured';
      const result = await rpc(operation, {
        p_id: selected.id, p_odometer: finishFields.odometer.valueAsNumber,
        ...(managedEnd ? { p_end_local: finishFields.endTime.value || reportSaturday(selected.started_at) } : {}),
        p_mode: selected.transport_mode || selected.journey_report_fleet || mode, p_brand: selected.truck_brand || finishFields.brand.value,
        p_left: total ? (interim ? finishFields.totalFuel.valueAsNumber : null) : finishFields.leftFuel.valueAsNumber,
        p_right: total ? null : finishFields.rightFuel.valueAsNumber,
        ...(interim ? {} : { p_total: total ? finishFields.totalFuel.valueAsNumber : null }),
        p_board_l100: canEditMetrics && finishFields.boardRate.value ? finishFields.boardRate.valueAsNumber : null,
        p_eco_score: canEditMetrics && finishFields.ecoScore.value ? finishFields.ecoScore.valueAsNumber : null
      });
      const fuelEntry = finishFields.fuelEntry.value;
      const enteredEnd = finishFields.endTime.value;
      finish.reset();
      if (interim) finishFields.endTime.value = enteredEnd;
      finishFields.fuelEntry.value = fuelEntry;
      if (!interim) resetExpenseForm();
      await refresh(result.id);
      setStatus(interim ? 'reports.progressSaved' : 'tripFinished');
    }, mutationFailed);
  });

  for (const control of [printSelected, accountingPdf, accountingCsv, payrollButton, find('PayrollHistory'), find('SelectVisibleLabel')]) {
    control.hidden = !canManageReports;
  }
  setupHistoryTable();
  startReviews.hidden = !canReviewStartDates;
  fuelReviews.hidden = !canManageReports;
  try {
    const modes = await rpc('journey_expense_approval_modes');
    approvals.hidden = !modes?.length;
    canReview ||= Boolean(modes?.length);
  } catch (error) {
    if (!canDrive) {
      setStatus(databaseErrorKey(error) || 'approval.loadError', true);
      return;
    }
  }
  if (canReview) editButton.removeAttribute('data-i18n');
  if (canDrive || canReview) await run(async () => {
    await refresh();
    setStatus();
  }, loadFailed);
  else setStatus('approval.noAccess', true);
  if (!approvals.hidden || canReviewStartDates) {
    pendingCounts = await updateReviewBadges();
    await openLinkedApproval();
  }
  if (canDrive || canReview || canReviewStartDates) setTimeout(watchReviewChanges, 15000);
}
