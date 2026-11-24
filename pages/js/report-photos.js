import { t } from '../../i18n.js';

const MAX_BYTES = 768 * 1024;
const DOCUMENT_BYTES = 1024 * 1024;
const SAFE_IMAGE_TYPES = new Set(['image/jpeg', 'image/png', 'image/webp']);

function photoError(key, file, cause) {
  return new Error(t('photoUpload.' + key).replace('{file}', file.name), { cause });
}

export function isReportPhoto(file) {
  return Boolean(file && (file.type.startsWith('image/') || /\.(jpe?g|png|webp|heic|heif|avif)$/i.test(file.name)));
}

async function decodeImage(file) {
  if (typeof createImageBitmap === 'function') {
    try {
      const bitmap = await createImageBitmap(file);
      return { image: bitmap, width: bitmap.width, height: bitmap.height, close: () => bitmap.close() };
    } catch {
      // Some browsers only decode camera formats through an image element.
    }
  }
  const url = URL.createObjectURL(file);
  try {
    const image = new Image();
    await new Promise((resolve, reject) => {
      image.onload = resolve;
      image.onerror = reject;
      image.src = url;
    });
    return { image, width: image.naturalWidth, height: image.naturalHeight, close: () => URL.revokeObjectURL(url) };
  } catch (error) {
    URL.revokeObjectURL(url);
    throw error;
  }
}

export async function compressReportPhoto(file, { documentPhoto = false, smaller = false } = {}) {
  if (!isReportPhoto(file) || !file.size) throw photoError('unsupported', file);
  let decoded;
  try {
    decoded = await decodeImage(file);
  } catch (error) {
    throw photoError('unsupported', file, error);
  }
  const maxBytes = smaller ? 256 * 1024 : documentPhoto ? DOCUMENT_BYTES : MAX_BYTES;
  const maxSide = smaller ? (documentPhoto ? 1400 : 1100) : documentPhoto ? 2200 : 1600;
  const longest = Math.max(decoded.width, decoded.height);
  let canvas;
  try {
    if (!decoded.width || !decoded.height) throw photoError('unsupported', file);
    if (SAFE_IMAGE_TYPES.has(file.type) && file.size <= maxBytes && longest <= maxSide) return file;

    canvas = document.createElement('canvas');
    const ctx = canvas.getContext('2d', { alpha: false });
    if (!ctx) throw photoError('processing', file);
    let scale = Math.min(1, maxSide / longest);
    for (let attempt = 0; attempt < 7; attempt++) {
      canvas.width = Math.max(1, Math.round(decoded.width * scale));
      canvas.height = Math.max(1, Math.round(decoded.height * scale));
      ctx.fillStyle = '#fff';
      ctx.fillRect(0, 0, canvas.width, canvas.height);
      ctx.drawImage(decoded.image, 0, 0, canvas.width, canvas.height);
      const quality = Math.max(0.52, (documentPhoto ? 0.86 : 0.8) - attempt * 0.05);
      const blob = await new Promise(resolve => canvas.toBlob(resolve, 'image/jpeg', quality));
      if (blob?.size > 0 && blob.size <= maxBytes) {
        const name = (file.name.replace(/\.[^.]+$/, '') || 'photo') + '.jpg';
        return new File([blob], name, { type: 'image/jpeg', lastModified: file.lastModified });
      }
      scale *= 0.8;
    }
    throw photoError('processing', file);
  } finally {
    decoded.close();
    if (canvas) canvas.width = canvas.height = 0;
  }
}

export function safePhotoName(file) {
  return file.name.toLowerCase().replace(/[^a-z0-9._-]+/g, '-').replace(/^-+|-+$/g, '') || 'photo.jpg';
}

export async function removeReportPhotos(bucket, rows) {
  if (!rows.length) return;
  try {
    const { error } = await bucket.remove(rows.map(row => row.file_path));
    if (error) throw error;
  } catch (error) {
    console.warn('Report photo cleanup:', error);
  }
}

export async function uploadReportPhotos(bucket, entries, pathFor) {
  const rows = [];
  try {
    for (const [index, entry] of entries.entries()) {
      const { category, file } = entry;
      const documentPhoto = category === 'document';
      let upload = await compressReportPhoto(file, { documentPhoto });
      let path = pathFor(upload, category, index);
      const options = { cacheControl: '3600', upsert: false };
      let { error } = await bucket.upload(path, upload, { ...options, contentType: upload.type });
      if (error && (Number(error.statusCode ?? error.status) === 413 || /maximum allowed size|too large|size limit/i.test(error.message))) {
        upload = await compressReportPhoto(upload, { documentPhoto, smaller: true });
        path = pathFor(upload, category, index);
        ({ error } = await bucket.upload(path, upload, { ...options, contentType: upload.type }));
      }
      if (error) throw photoError('uploadFailed', file, error);
      rows.push({ category, file_path: path, file_name: upload.name, mime_type: upload.type, size_bytes: upload.size });
    }
    return rows;
  } catch (error) {
    await removeReportPhotos(bucket, rows);
    throw error;
  }
}

export async function saveReportWithPhotos(supabase, rpc, args, bucket, photos) {
  const { error } = await supabase.rpc(rpc, { ...args, p_photos: photos });
  if (!error) return;
  // An explicit database error rolls back the transaction. Keep files if the save outcome is unknown.
  if (/^(22|23|42|P0)[0-9A-Z]{3}$/.test(error.code || '') || error.code === 'PGRST202') {
    await removeReportPhotos(bucket, photos);
  }
  throw error;
}
