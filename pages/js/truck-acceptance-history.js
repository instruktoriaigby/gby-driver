const criteriaLabels = {
  platform_condition: 'platform_condition', platform_order: 'platform_order', safety_fences_condition: 'safety_fences',
  semi_trailer_condition: 'semi_trailer_condition', straps_condition: 'straps', work_inventory_condition: 'work_inventory',
  fastening_condition: 'fastening', exterior_cleanliness: 'exterior_cleanliness', windshield_condition: 'windshield',
  lights_condition: 'lights'
};
const ratings = {
  blokas: 'block', block: 'block', ispejimas: 'warning', warning: 'warning',
  gerai: 'good', good: 'good', puikiai: 'excellent', excellent: 'excellent',
  'su pazeidimais': 'windshield_damaged', damaged: 'windshield_damaged',
  'minimalus pazeidimai': 'windshield_minor', minor: 'windshield_minor',
  'be pazeidimu': 'windshield_ok', ok: 'windshield_ok',
  veikia: 'lights_working', working: 'lights_working', neveikia: 'lights_not_working',
  not_working: 'lights_not_working', pazeisti: 'lights_damaged', damaged_lights: 'lights_damaged'
};

function element(tag, text = '', className = '') {
  const node = document.createElement(tag);
  node.textContent = text;
  node.className = className;
  return node;
}

export function initTruckAcceptanceHistory({ supabase, mode, tr }) {
  const root = document.getElementById('truckAcceptanceHistory');
  if (!root) return () => {};
  const form = root.querySelector('form');
  const status = root.querySelector('[data-history-status]');
  const results = root.querySelector('[data-history-results]');
  const pagination = root.querySelector('[data-history-pagination]');
  const pageLabel = root.querySelector('[data-history-page]');
  const previous = root.querySelector('[data-history-prev]');
  const next = root.querySelector('[data-history-next]');
  const locale = document.documentElement.lang || 'lt';
  const number = new Intl.NumberFormat(locale);
  const date = new Intl.DateTimeFormat(locale, { dateStyle: 'medium', timeZone: 'UTC' });
  const translate = (key, fallback = '') => tr('truck_acceptance.' + key, fallback);
  const history = key => translate('history.' + key, key);
  const isFlagged = score => score.severity === 'warning' || score.severity === 'block';
  let query = '', page = 0, request = 0;
  root.classList.remove('hidden');

  function reportRow(report) {
    const { quality } = report;
    const red = isFlagged(quality);
    const row = element('details', '', 'rounded-xl border p-3 ' + (red ? 'border-red-500 bg-red-950' : 'border-slate-700 bg-slate-800'));
    const summary = element('summary', '', 'cursor-pointer');
    const day = report.report_date ? date.format(new Date(report.report_date.slice(0, 10) + 'T00:00:00Z')) : '—';
    const score = quality.maximum ? number.format(quality.points) + '/' + number.format(quality.maximum) : '—';
    const heading = element('span', [report.truck_number, report.driver_name, day].filter(Boolean).join(' · '), 'font-semibold');
    summary.append(heading, element('span', ' · ' + history('score') + ' ' + score, 'text-slate-200'));
    if (red) summary.append(element('strong', ' · ' + translate(quality.severity, quality.severity), 'text-red-300'));
    const list = element('dl', '', 'mt-3 grid grid-cols-1 gap-2 sm:grid-cols-2');
    for (const criterion of quality.criteria) {
      const item = element('div', '', 'rounded-lg bg-slate-900 p-2');
      const caption = criterion.key === 'exterior_cleanliness' && mode === 'truck'
        ? 'truck_exterior_cleanliness' : criteriaLabels[criterion.key];
      item.append(element('dt', translate(caption, caption), 'text-sm text-slate-300'));
      const rating = Object.hasOwn(ratings, criterion.rating) ? translate(ratings[criterion.rating], criterion.value) : criterion.value;
      const points = criterion.points == null ? '' : ' · ' + number.format(criterion.points) + '/3';
      item.append(element('dd', rating + points, ['blokas', 'block', 'ispejimas', 'warning'].includes(criterion.rating)
        ? 'font-semibold text-red-300' : 'font-semibold'));
      list.append(item);
    }
    row.append(summary, list);
    return row;
  }

  async function load() {
    if (!query) return;
    const version = ++request;
    status.textContent = history('loading');
    status.classList.remove('text-red-300');
    previous.disabled = next.disabled = true;
    results.replaceChildren();
    try {
      const { data, error } = await supabase.rpc('truck_acceptance_history', { p_mode: mode, p_search: query, p_page: page });
      if (version !== request || !root.isConnected) return;
      if (error) throw error;
      status.textContent = data.total
        ? history('found').replace('{total}', number.format(data.total)).replace('{flagged}', number.format(data.flagged))
        : history('empty');
      status.classList.toggle('text-red-300', data.flagged > 0);
      results.replaceChildren(...data.reports.map(reportRow));
      pagination.hidden = data.total <= 25;
      pageLabel.textContent = number.format(page + 1) + ' / ' + number.format(Math.ceil(data.total / 25));
      previous.disabled = page === 0;
      next.disabled = (page + 1) * 25 >= data.total;
    } catch {
      if (version !== request || !root.isConnected) return;
      pagination.hidden = true;
      status.textContent = history('error');
    }
  }

  form.addEventListener('submit', event => {
    event.preventDefault();
    query = form.elements.search.value.trim();
    page = 0;
    pagination.hidden = true;
    if (query.length < 2) {
      request++;
      results.replaceChildren();
      status.textContent = history('short');
      status.classList.remove('text-red-300');
      return;
    }
    void load();
  });
  previous.addEventListener('click', () => { if (page > 0) { page--; void load(); } });
  next.addEventListener('click', () => { page++; void load(); });
  return () => { page = 0; void load(); };
}
