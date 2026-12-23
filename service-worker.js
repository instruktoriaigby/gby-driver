const CACHE_NAME = 'gby-driver-v181';

const STATIC_ASSETS = [
  '/',
  '/index.html',
  '/styles.css',
  '/main.js?v=181',
  '/i18n.js',
  '/manifest.json',
  '/pages/login.html',
  '/pages/dashboard.html',
  '/pages/defektas.html',
  '/pages/instrukcijos.html',
  '/pages/js/instrukcijos.js',
  '/pages/uzduotys.html',
  '/pages/vilkiko-priemimas.html',
  '/pages/js/vilkiko-priemimas.js',
  '/pages/js/truck-acceptance-history.js',
  '/pages/js/uzduotys.js',
  '/pages/js/task-quizzes.js',
  '/pages/js/task-quiz-print.js',
  '/pages/js/instruction-quiz-register.js',
  '/pages/keliones-lapas.html?v=181',
  '/pages/keliones-payroll.html',
  '/pages/js/keliones-lapas.js?v=181',
  '/pages/js/keliones-dossier.js?v=181',
  '/pages/js/keliones-office.js?v=181',
  '/pages/js/keliones-rating.js?v=179',
  '/pages/js/keliones-order-file.js?v=179',
  '/pages/js/keliones-incident-files.js',
  '/pages/js/keliones-incident-files.js?v=181',
  '/pages/js/keliones-incident-warnings.js',
  '/pages/js/keliones-accounting.js',
  '/pages/js/keliones-payroll.js',
  '/pages/js/keliones-payroll-workbook.js',
  '/pages/js/keliones-pdf.js',
  '/pages/js/keliones-metrics.js',
  '/pages/js/report-photos.js',
  '/assets/gby-letterhead-logo.png',
  '/assets/gby-letterhead-footer.png',
  '/pages/nustatymai.html',
  '/pages/js/nustatymai.js',
  '/pages/js/journey-approval-contacts.js',
  '/locales/lt.json',
  '/locales/en.json',
  '/locales/ru.json',
  '/Logo_GBY.jpg',
  '/VIN.jpg',
  '/TOLI.jpg',
  '/ARTI.jpg',
  '/DOK.jpg',
  '/assets/icons/icon-192.png',
  '/assets/icons/icon-512.png'
];

self.addEventListener('install', event => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then(cache => cache.addAll(STATIC_ASSETS.map(path => new Request(path, { cache: 'reload' }))))
      .catch(error => {
        console.warn('Cache install skipped:', error);
      })
  );

  self.skipWaiting();
});

self.addEventListener('activate', event => {
  event.waitUntil(
    caches.keys().then(keys =>
      Promise.all(
        keys
          .filter(key => key !== CACHE_NAME)
          .map(key => caches.delete(key))
      )
    )
  );

  self.clients.claim();
});

self.addEventListener('fetch', event => {
  const request = event.request;

  if (request.method !== 'GET') {
    return;
  }

  const url = new URL(request.url);

  if (url.protocol !== 'http:' && url.protocol !== 'https:') {
    return;
  }

  if (
    url.hostname.includes('supabase.co') ||
    url.hostname.includes('supabase.in') ||
    url.pathname.includes('/storage/')
  ) {
    return;
  }

  event.respondWith(
    fetch(request)
      .then(response => {
        if (!response || response.status !== 200 || response.type === 'opaque') {
          return response;
        }

        const responseClone = response.clone();

        caches.open(CACHE_NAME).then(cache => {
          cache.put(request, responseClone).catch(error => {
            console.warn('Cache put skipped:', error);
          });
        });

        return response;
      })
      .catch(() => caches.match(request))
  );
});
