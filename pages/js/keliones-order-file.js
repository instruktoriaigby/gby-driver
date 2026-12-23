const headerKey = value => value.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().replace(/[^a-z]/g, '');
const dayMs = 86400000;
const excelEpoch = Date.UTC(1899, 11, 30);
const plateLetters = { А: 'A', В: 'B', Е: 'E', К: 'K', М: 'M', Н: 'H', О: 'O', Р: 'P', С: 'C', Т: 'T', У: 'Y', Х: 'X', І: 'I' };

function orderTruck(value) {
  return value.split('/', 1)[0].toUpperCase().replace(/[\s-]/g, '')
    .replace(/[АВЕКМНОРСТУХІ]/g, letter => plateLetters[letter]);
}

function orderDate(value) {
  const text = value.trim().replace(/^(\d{4})\.(\d{2})\.(\d{2})(?=$|[ T])/, '$1-$2-$3');
  const iso = /^(\d{4}-\d{2}-\d{2})(?:[ T]\d{2}:\d{2}(?::\d{2})?)?$/.exec(text);
  let date;
  if (iso) {
    date = new Date(iso[1] + 'T00:00:00Z');
    if (!Number.isFinite(date.getTime()) || date.toISOString().slice(0, 10) !== iso[1]) return null;
  } else if (/^\d{5}(?:[.,]\d+)?$/.test(text)) {
    date = new Date(excelEpoch + Number.parseInt(text, 10) * dayMs);
  } else {
    return null;
  }
  const year = date.getUTCFullYear();
  return year >= 2000 && year < 2100 ? date.toISOString().slice(0, 10) : null;
}

export async function readJourneyOrderFile(file) {
  if (file.size > 100 * 1024 * 1024) throw new Error('fileTooLarge');
  const bytes = await file.arrayBuffer();
  const bom = new Uint8Array(bytes, 0, Math.min(2, bytes.byteLength));
  let text;
  if (bom[0] === 255 && bom[1] === 254) {
    text = new TextDecoder('utf-16le').decode(bytes);
  } else if (bom[0] === 254 && bom[1] === 255) {
    text = new TextDecoder('utf-16be').decode(bytes);
  } else {
    try {
      text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
    } catch {
      text = new TextDecoder('windows-1257').decode(bytes);
    }
  }

  const firstLine = text.split(/\r?\n/, 1)[0];
  const delimiter = firstLine.includes(';') ? ';' : firstLine.includes('\t') ? '\t' : ',';
  const field = new RegExp(`("(?:[^"]|"")*"|[^${delimiter}\\r\\n"]*)(${delimiter}|\\r\\n|\\r|\\n|$)`, 'y');
  const grouped = new Map();
  const dateCache = new Map();
  const cachedDate = value => {
    if (!dateCache.has(value)) dateCache.set(value, orderDate(value));
    return dateCache.get(value);
  };
  const required = ['masina', 'pasikrovimodata', 'uzsakymas'];
  let columns;
  let width;
  let firstLoading;
  let lastLoading;
  let duplicates = 0;
  let skipped = 0;
  let row = [];

  while (field.lastIndex < text.length) {
    const match = field.exec(text);
    if (!match) throw new Error('invalidFile');
    const raw = match[1];
    const index = row.length;
    const value = !columns || columns.includes(index)
      ? raw.startsWith('"') ? raw.slice(1, -1).replaceAll('""', '"') : raw
      : '';
    row.push(value);
    if (match[2] === delimiter && field.lastIndex < text.length) continue;
    if (match[2] === delimiter) row.push('');

    if (!columns) {
      const headers = row.map(headerKey);
      columns = required.map(name => headers.indexOf(name));
      if (columns.includes(-1)) throw new Error('invalidHeaders');
      width = row.length;
    } else if (row.length !== 1 || row[0].trim()) {
      const truck = orderTruck(row[columns[0]] || '');
      const loaded = cachedDate(row[columns[1]] || '');
      const orderNumber = (row[columns[2]] || '').trim().toUpperCase();
      if (row.length !== width || !/^[A-Z0-9]{2,20}$/.test(truck) || !loaded
        || !orderNumber || orderNumber.length > 120) {
        skipped++;
      } else {
        const key = `${truck}|${loaded}|${orderNumber}`;
        if (grouped.has(key)) duplicates++;
        else grouped.set(key, { truck_number: truck, loaded_on: loaded, order_number: orderNumber, quantity: 1 });
        if (!firstLoading || loaded < firstLoading) firstLoading = loaded;
        if (!lastLoading || loaded > lastLoading) lastLoading = loaded;
      }
    }
    row = [];
  }
  if (!columns) throw new Error('invalidHeaders');
  if (!grouped.size) throw new Error('emptyFile');

  return { rows: [...grouped.values()], included: grouped.size, skipped, duplicates, firstLoading, lastLoading };
}
