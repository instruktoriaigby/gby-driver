const headers = {
  traffic_accident: ['nr', 'ivykio data', 'vilkikas', 'vairuotojo vardas pavarde'],
  cargo_damage: ['ivykio id', 'data', 'autovezis', 'vairuotojas']
};
const cellText = value => String(value ?? '').trim();
const headerText = value => cellText(value).toLowerCase().normalize('NFD')
  .replace(/\p{M}/gu, '').replace(/\s/g, ' ').replace(/[^a-z0-9 ]/g, '').replace(/ +/g, ' ').trim();
const claimStatus = value => {
  const status = cellText(value).toUpperCase().replace(/\s/g, '');
  return ['I', 'G', 'G/A'].includes(status) ? status : null;
};

function incidentDate(value, XLSX, date1904) {
  let year, month, day;
  if (typeof value === 'number') {
    const date = XLSX.SSF.parse_date_code(value, { date1904 });
    if (!date) return null;
    ({ y: year, m: month, d: day } = date);
  } else {
    const text = cellText(value);
    const iso = /^(\d{4})[-./](\d{1,2})[-./](\d{1,2})(?:[T ].*)?$/.exec(text);
    const local = /^(\d{1,2})[-./](\d{1,2})[-./](\d{4})$/.exec(text);
    if (iso) [, year, month, day] = iso.map(Number);
    else if (local) [, day, month, year] = local.map(Number);
    else return null;
  }
  const date = new Date(Date.UTC(year, month - 1, day));
  if (year < 1900 || date.getUTCFullYear() !== year || date.getUTCMonth() !== month - 1 || date.getUTCDate() !== day) return null;
  return date.toISOString().slice(0, 10);
}

export function incidentWorkbookRows(workbook, kind, XLSX) {
  if (kind === 'toyota_audit') return toyotaWorkbookRows(workbook, XLSX);
  const expected = headers[kind];
  if (!expected) throw new Error('layout');
  for (const name of workbook.SheetNames) {
    const sheet = workbook.Sheets[name];
    if (!sheet['!ref']) continue;
    const range = XLSX.utils.decode_range(sheet['!ref']);
    if (range.e.r - range.s.r > 20000 || range.e.c - range.s.c > 250) throw new Error('size');
    const matrix = XLSX.utils.sheet_to_json(sheet, { header: 1, defval: null, blankrows: true });
    const header = matrix.slice(0, 20).findIndex(row => {
      const labels = row.map(headerText);
      return expected.slice(0, 3).every(label => labels.includes(label));
    });
    if (header < 0) continue;
    const labels = matrix[header].map(headerText);
    const [idCol, dateCol, plateCol, driverCol] = expected.map(label => labels.indexOf(label));
    const trafficIdCols = kind === 'traffic_accident' ? labels.flatMap((label, index) => label === 'nr' ? [index] : []) : [];
    const column = names => labels.findIndex(label => names.includes(label));
    const indicatorCol = column(['pozymis', 'ivykio pozymis', 'indicator', 'flag']);
    const claimCol = column(['pretenzijos busena', 'pretenzijos statusas', 'pretenzijos tipas', 'pretenzijos rusis',
      'pretenzijos kodas', 'pretenzija', 'statusas', 'busena', 'claim status', 'status', 'igga', 'ig']);
    const loadingCol = column(['pasikrovimo vieta', 'pakrovimo vieta', 'pakr vieta', 'pasikrovimas', 'pakrovimas', 'loading place']);
    const unloadingCol = column(['issikrovimo vieta', 'iskrovimo vieta', 'nukr vieta', 'issikrovimas', 'iskrovimas', 'unloading place']);
    const detailCol = (kind === 'cargo_damage' ? 17 : 10) - range.s.c;
    const namedDetail = column(kind === 'cargo_damage'
      ? ['pazeidimas', 'pazeidimo aprasymas']
      : ['aplinkybes', 'ivykio aplinkybes', 'eismo ivykio aplinkybes']);
    const commentCol = column(['komentaras', 'komentarai', 'pastaba', 'pastabos', 'comment', 'comments']);
    const rows = [];
    const invalid = [];
    for (let index = header + 1; index < matrix.length; index++) {
      const row = matrix[index];
      const originalId = cellText(row[idCol]);
      const accidentId = trafficIdCols.map(col => cellText(row[col])).find(value => /^ACC[\s-]*\d+$/i.test(value));
      const id = accidentId || originalId;
      const dateValue = row[dateCol];
      const rawPlate = cellText(row[plateCol]);
      if (!id && !cellText(dateValue) && !rawPlate) continue;
      const rowNo = range.s.r + index + 1;
      const eventDate = incidentDate(dateValue, XLSX, workbook.Workbook?.WBProps?.date1904);
      if (!id || id.length > 150 || !eventDate) {
        invalid.push({ source_row: rowNo, source_id: id, result: 'invalid' });
        continue;
      }
      const plate = rawPlate.split('/')[0].toUpperCase().replace(/[\s-]/g, '');
      const readOptional = (col, max) => cellText(row[col]).slice(0, max) || null;
      const sourceDetail = readOptional(namedDetail >= 0 ? namedDetail : detailCol, 1000);
      rows.push({
        row_no: rowNo, external_id: id, event_date: eventDate,
        ...(accidentId && /^\d+$/.test(originalId) ? { legacy_id: originalId } : {}),
        plate: /^[A-Z0-9]{2,20}$/.test(plate) ? plate : null,
        driver: cellText(row[driverCol]).slice(0, 150) || null,
        indicator: readOptional(indicatorCol, 150),
        comment: sourceDetail || readOptional(commentCol, 1000),
        claim_status: kind === 'cargo_damage' ? claimStatus(row[claimCol]) || claimStatus(row[indicatorCol]) : null,
        loading_place: readOptional(loadingCol, 250),
        unloading_place: readOptional(unloadingCol, 250)
      });
    }
    if (rows.length > 5000) throw new Error('size');
    return { rows, invalid };
  }
  throw new Error('layout');
}

function toyotaWorkbookRows(workbook, XLSX) {
  const sheet = workbook.Sheets.Registras;
  if (!sheet?.['!ref']) throw new Error('layout');
  const range = XLSX.utils.decode_range(sheet['!ref']);
  if (range.e.r - range.s.r > 20000 || range.e.c - range.s.c > 250) throw new Error('size');
  const matrix = XLSX.utils.sheet_to_json(sheet, { header: 1, defval: null, blankrows: true });
  const required = ['data', 'vilkiko numeris', 'audito tipas', 'parkas'];
  const labels = matrix.slice(0, 20).map(row => row.map(headerText));
  const header = labels.findIndex(row => required.every(label => row.includes(label)));
  if (header < 0) throw new Error('layout');
  const [day, vehicle, type, fleet] = required.map(label => labels[header].indexOf(label));
  const notes = labels[header].indexOf('komentaras');
  const location = labels[header].indexOf('vieta');
  const driver = labels[header].findIndex(name => ['vairuotojas istoriniai irasai', 'vairuotojas'].includes(name));
  const severity = {
    'vairuotojo blokas': 'driver_block',
    'vilkiko blokas': 'truck_block',
    'ispejimas warning': 'warning'
  };
  const rows = [];
  const invalid = [];
  const seen = new Set();
  for (let index = header + 1; index < matrix.length; index++) {
    const row = matrix[index];
    if (![day, vehicle, type, fleet].some(col => cellText(row[col]))) continue;
    const rowNo = range.s.r + index + 1;
    const plate = cellText(row[vehicle]).toUpperCase().replace(/[\s-]/g, '');
    const eventDate = incidentDate(row[day], XLSX, workbook.Workbook?.WBProps?.date1904);
    const eventType = headerText(row[type]);
    const eventKind = severity[eventType];
    const comment = cellText(row[notes]).slice(0, 1000) || null;
    const place = cellText(row[location]).slice(0, 250) || null;
    const source = { source_row: rowNo, source_id: [eventDate, plate].filter(Boolean).join(' · ') };
    const key = JSON.stringify([eventDate, plate, eventKind, place, comment]);
    if (cellText(row[fleet]).toUpperCase() === 'EXP' || eventType === 'pataisymas adjusted') {
      invalid.push({ ...source, result: 'audit_excluded' });
    } else if (cellText(row[fleet]).toUpperCase() !== 'GBY' || !eventDate || !/^[A-Z0-9]{2,20}$/.test(plate) || !eventKind) {
      invalid.push({ ...source, result: 'audit_invalid' });
    } else if (seen.has(key)) {
      invalid.push({ ...source, result: 'duplicate' });
    } else {
      seen.add(key);
      rows.push({ row_no: rowNo, event_date: eventDate, plate, kind: eventKind, comment, place,
        driver: cellText(row[driver]).slice(0, 250) || null });
    }
  }
  if (rows.length > 5000) throw new Error('size');
  return { rows, invalid };
}

let reader;
export function loadJourneySpreadsheet() {
  if (globalThis.XLSX) return Promise.resolve(globalThis.XLSX);
  reader ??= new Promise((resolve, reject) => {
    const script = document.createElement('script');
    script.src = new URL('../../assets/xlsx-0.20.3.min.js', import.meta.url);
    script.onload = () => resolve(globalThis.XLSX);
    script.onerror = () => reject(new Error('reader'));
    document.head.append(script);
  }).catch(error => {
    reader = undefined;
    throw error;
  });
  return reader;
}

export async function readIncidentFile(file, kind) {
  if (!file || file.size > 12 * 1024 * 1024) throw new Error('size');
  const XLSX = await loadJourneySpreadsheet();
  const contents = await file.arrayBuffer();
  let workbook;
  if (/\.csv$/i.test(file.name)) {
    let csv;
    try {
      csv = new TextDecoder('utf-8', { fatal: true }).decode(contents);
    } catch {
      csv = new TextDecoder('windows-1257').decode(contents);
    }
    workbook = XLSX.read(csv, { type: 'string', raw: true });
  } else {
    workbook = XLSX.read(contents, { raw: true });
  }
  return incidentWorkbookRows(workbook, kind, XLSX);
}
