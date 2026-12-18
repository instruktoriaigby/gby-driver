const yearFormat = new Intl.DateTimeFormat('en', { year: 'numeric', timeZone: 'Europe/Vilnius' });
const nameKey = name => name.trim().replace(/_[0-9]{4}$/, '').replace(/\s+/g, ' ').toLowerCase();
const escapeHtml = text => String(text).replaceAll('&', '&amp;').replaceAll('<', '&lt;')
  .replaceAll('>', '&gt;').replaceAll('"', '&quot;');
const selector = '[data-driver-warning-name]';
const conductColor = '#a21caf';
const misconductColor = '#b45309';
const hasConductFlag = counts => counts?.conduct?.active === true || Boolean(counts?.conduct_comment)
  || counts?.misconduct_fraud_count > 0;

export function incidentYear(value = Date.now()) {
  return /^\d{4}-\d{2}-\d{2}$/.test(value) ? Number(value.slice(0, 4)) : Number(yearFormat.format(new Date(value)));
}

function warningTypes(counts, tr) {
  return [
    { count: counts?.traffic_accident_count, minimum: 3, color: '#b21e34', ink: '#fff', key: 'warning' },
    { count: counts?.cargo_defect_count, minimum: 5, color: '#facc15', ink: '#171717', key: 'cargoWarning' },
    { count: counts?.misconduct_count, minimum: 1, color: misconductColor, ink: '#fff', key: 'misconductWarning' },
    { count: hasConductFlag(counts) ? 1 : 0, minimum: 1,
      color: conductColor, ink: '#fff', key: 'conductWarning' },
    { count: counts?.active_task_count ?? counts?.active_tasks?.length, minimum: 1,
      color: '#2563eb', ink: '#fff', key: 'taskWarning', showCount: true }
  ].filter(item => item.count >= item.minimum).map(({ count, color, ink, key, showCount }) => ({
    color, ink, symbol: showCount ? String(count) : '!', label: tr('incidentHistory.' + key).replace('{count}', count)
  }));
}

export function driverWarningHtml(counts, tr, includeComment = false) {
  const marks = warningTypes(counts, tr).map(({ color, ink, label, symbol }) =>
    ` <span role="img" aria-label="${escapeHtml(label)}" title="${escapeHtml(label)}"
      style="display:inline-block;min-width:1em;padding:0 0.15em;line-height:1em;text-align:center;border-radius:1em;border:1px solid ${color};background:${color};color:${ink};font-weight:bold;print-color-adjust:exact;-webkit-print-color-adjust:exact">${symbol}</span>`
  ).join('');
  return marks + (includeComment && counts?.conduct_comment
    ? ' <span>' + escapeHtml(tr('incidentHistory.conductWarning')) + ' · ' + escapeHtml(counts.conduct_comment) + '</span>' : '');
}

export function driverWarningMarkers(counts, tr) {
  return warningTypes(counts, tr).map(({ color, ink, label, symbol }) => {
    const marker = document.createElement('span');
    marker.textContent = symbol;
    marker.className = 'mx-0.5 inline-flex h-4 min-w-4 items-center justify-center rounded-full px-0.5 text-xs font-bold align-middle';
    marker.style.backgroundColor = color;
    marker.style.color = ink;
    marker.title = label;
    marker.setAttribute('role', 'img');
    marker.setAttribute('aria-label', label);
    return marker;
  });
}

export function createDriverWarnings(root, rpc, tr) {
  const cache = new Map();
  const waiting = new Map();
  let taskRequest;
  let conductRequest;
  let scheduled = false;

  function loadYear(year) {
    if (cache.has(year)) return cache.get(year);
    const pending = new Promise((resolve, reject) => waiting.set(year, { resolve, reject }));
    cache.set(year, pending);
    if (!scheduled) {
      scheduled = true;
      queueMicrotask(async () => {
        scheduled = false;
        const batch = [...waiting].map(([year, handlers]) => [year, { ...handlers, request: cache.get(year) }]);
        waiting.clear();
        try {
          const years = batch.map(([year]) => year);
          const [records, flags, misconduct] = await Promise.all([
            rpc('journey_annual_driver_warnings', { p_years: years }),
            conductRequest ??= rpc('journey_driver_conduct_flags', {}).catch(() => []),
            rpc('journey_driver_misconduct_warnings', { p_years: years }).catch(() => [])
          ]);
          for (const [year, { resolve }] of batch) {
            const rows = new Map(records.filter(row => row.year === year).map(row => [row.driver_id, row]));
            for (const flag of flags) {
              const prior = rows.get(flag.driver_id);
              rows.set(flag.driver_id, { ...flag, ...prior, year,
                name_keys: [...new Set([...(prior?.name_keys ?? []), ...flag.name_keys])] });
            }
            for (const entry of misconduct.filter(row => row.year === year)) {
              const identity = entry.driver_id ?? entry.historical_driver_key;
              const prior = rows.get(identity);
              rows.set(identity, { ...prior, ...entry,
                name_keys: [...new Set([...(prior?.name_keys ?? []), ...entry.name_keys])] });
            }
            resolve([...rows.values()]);
          }
        } catch (error) {
          for (const [year, { reject, request }] of batch) {
            reject(error);
            if (cache.get(year) === request) cache.delete(year);
          }
        }
      });
    }
    return pending;
  }

  function lookup(records, name, driverId, fleet) {
    if (driverId) return records.find(record => record.driver_id === driverId);
    const key = nameKey(name);
    const account = records.find(record => record.name_keys.includes(key));
    const historical = fleet && records.find(record => record.historical_driver_key === fleet + ':' + key);
    return historical ? { ...account, ...historical } : account;
  }

  async function decorateTasks(node) {
    const request = taskRequest ??= rpc('journey_driver_active_task_counts', {});
    try {
      const records = await request;
      if (taskRequest !== request) return;
      const counts = lookup(records, node.dataset.driverTaskName, node.dataset.driverTaskId);
      node.replaceChildren(...driverWarningMarkers(counts, tr));
    } catch {
      if (taskRequest === request) taskRequest = undefined;
    }
  }

  function taskBadge(name, driverId) {
    const node = document.createElement('span');
    node.dataset.driverTaskName = name;
    if (driverId) node.dataset.driverTaskId = driverId;
    void decorateTasks(node);
    return node;
  }

  async function decorate(node) {
    const year = Number(node.dataset.warningYear);
    const request = loadYear(year);
    try {
      const records = await request;
      if (cache.get(year) !== request) return;
      const name = node.dataset.driverWarningName;
      const counts = lookup(records, name, node.dataset.warningDriverId, node.dataset.warningFleet);
      if (node.tagName === 'OPTION') {
        const flagged = hasConductFlag(counts);
        node.textContent = name + (counts?.traffic_accident_count >= 3 ? ' ❗' : '') + (counts?.cargo_defect_count >= 5 ? ' ⚠️' : '')
          + (counts?.misconduct_count > 0 ? ' !' : '') + (flagged ? ' !' : '');
        node.style.color = flagged ? conductColor : counts?.misconduct_count > 0 ? misconductColor : '';
      } else {
        node.replaceChildren(node.dataset.warningOnly ? '' : name, ...driverWarningMarkers(counts, tr));
      }
    } catch {
      // The driver name is still available while warnings cannot be loaded.
    }
  }

  function watch(node, name, year, driverId, warningOnly, fleet) {
    if (!name) return;
    node.dataset.driverWarningName = name;
    node.dataset.warningYear = year;
    if (driverId) node.dataset.warningDriverId = driverId;
    if (fleet) node.dataset.warningFleet = fleet;
    if (warningOnly) node.dataset.warningOnly = 'true';
    void decorate(node);
  }

  function name(name, year = incidentYear(), driverId, warningOnly = false, fleet) {
    const node = document.createElement('span');
    if (!warningOnly) node.textContent = name;
    watch(node, name, year, driverId, warningOnly, fleet);
    return node;
  }

  function refresh() {
    taskRequest = undefined;
    conductRequest = undefined;
    for (const year of cache.keys()) if (!waiting.has(year)) cache.delete(year);
    for (const node of root.querySelectorAll(selector)) if (node.dataset.driverWarningName) void decorate(node);
    for (const node of root.querySelectorAll('[data-driver-task-name]')) void decorateTasks(node);
  }

  async function records(years) {
    return (await Promise.all([...new Set(years)].map(loadYear))).flat();
  }

  return { name, records, lookup, watch, refresh, taskBadge };
}
