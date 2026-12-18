
import { t } from '../../i18n.js';
import { initJourneyApprovalContacts } from './journey-approval-contacts.js';

function initStaffAccountForm(supabase) {
  const panel = document.getElementById('staffAccountPanel');
  if (!panel) return;
  const form = panel.querySelector('form');
  const fields = form.querySelector('fieldset');
  const status = form.querySelector('[role="status"]');
  const errors = ['forbidden', 'invalid', 'invalidDate', 'exists'];
  panel.hidden = false;
  form.addEventListener('submit', async event => {
    event.preventDefault();
    if (fields.disabled || !form.reportValidity()) return;
    const body = Object.fromEntries(new FormData(form));
    fields.disabled = true;
    status.textContent = t('staffAccounts.creating');
    try {
      const { data, error } = await supabase.functions.invoke('create-staff-account', { body });
      if (!error && data?.code === 'created') {
        form.reset();
        status.textContent = t('staffAccounts.created');
      } else {
        const detail = await error?.context?.json?.().catch(() => null);
        status.textContent = t('staffAccounts.' + (errors.includes(detail?.code) ? detail.code : 'failed'));
      }
    } catch {
      status.textContent = t('staffAccounts.failed');
    } finally {
      fields.disabled = false;
    }
  });
}

export async function initNustatymai({ supabase, user, profile }) {
  const currentUser = user;
  const role = profile?.role || 'driver';

  const transportMode =
    profile?.transport_mode ||
    profile?.app_transport_mode ||
    profile?.effective_transport_mode ||
    'car_transporter';
  const instructionMode = profile?.effective_transport_mode || profile?.app_transport_mode || transportMode;

  const isAdmin = role === 'admin';

  const canManageInstructions = [
    'admin',
    'instructor',
    'truck_instructor'
  ].includes(role);

  const canOpenSettings = [
    'admin',
    'instructor',
    'master_driver',
    'truck_master_driver',
    'truck_instructor'
  ].includes(role);

  if (!canOpenSettings) {
    window.navigateTo('dashboard');
    return;
  }

  const typeSelect = document.getElementById('typeSelect');
  const langSelect = document.getElementById('instrLang');
  const instructionQuiz = document.getElementById('instructionQuiz');
  const instructionTest = document.getElementById('test');
  const quizStatus = document.getElementById('instructionQuizStatus');
  const blocks = document.querySelectorAll('.form-block');
  const instrList = document.getElementById('instrList');
  const instrSearch = document.getElementById('instrSearch');
  const instrSearchList = document.getElementById('instrSearchList');

  const instructionFormPanel = document.getElementById('instructionFormPanel');
  const dashboardPanel = document.getElementById('dashboardPanel');

  if (!typeSelect || !instrList || !langSelect) return;
  if (isAdmin) {
    initJourneyApprovalContacts(supabase, transportMode);
    initStaffAccountForm(supabase);
  }

  if (!canManageInstructions) {
    instructionFormPanel?.classList.add('hidden');
  }

  if (!isAdmin) {
    dashboardPanel?.classList.add('hidden');
  }

  let instructions = [];
  let instructionQuizzes = [];
  let quizListFailed = false;
  let editInstructionId = localStorage.getItem('editInstructionId') || null;

  function getTranslation(key, fallback) {
    const value = t(key);

    if (!value) return fallback;
    if (value === key) return fallback;

    return value;
  }

  function getCurrentLang() {
    return localStorage.getItem('lang') || profile?.lang || 'lt';
  }

  function getModeLabel(mode = transportMode) {
    const lang = getCurrentLang();

    const labels = {
      lt: {
        car_transporter: 'Autovežiai',
        truck: 'Vilkikai'
      },
      en: {
        car_transporter: 'Car transporters',
        truck: 'Trucks'
      },
      ru: {
        car_transporter: 'Автовозы',
        truck: 'Тягачи'
      }
    };

    return labels[lang]?.[mode] || labels.lt[mode] || mode;
  }

  function escapeHtml(value) {
    return String(value || '')
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');
  }

  function normalizeInstruction(row) {
    return {
      id: row.id,
      title: row.title || '',
      description: row.description || '',
      type: row.type || 'general',
      lang: row.lang || 'lt',
      transport_mode: row.transport_mode || 'car_transporter',
      video: row.video_url || '',
      test: row.test_url || '',
      quizId: row.quiz_id || null,
      pdf: row.pdf_url || '',
      link: row.link_url || '',
      avoid: row.avoid_text || '',
      load: row.load_text || '',
      unload: row.unload_text || ''
    };
  }

  async function loadInstructionsFromSupabase() {
    const { data, error } = await supabase
      .from('instructions')
      .select('*')
      .eq('transport_mode', instructionMode)
      .order('created_at', { ascending: false });

    if (error) {
      console.error('Instructions load error:', error);
      instructions = [];
      return;
    }

    instructions = (data || []).map(normalizeInstruction);

    console.log('Nustatymai instrukcijos užkrautos:', {
      transportMode: instructionMode,
      count: instructions.length
    });
  }

  async function refreshInstructionsUi() {
    await loadInstructionsFromSupabase();
    fillSearchSuggestions();
    renderInstrList();
  }

  await loadInstructionsFromSupabase();
  if (canManageInstructions) {
    const { data, error } = await supabase.rpc('task_quiz_list', { p_mode: instructionMode });
    instructionQuizzes = data ?? [];
    quizListFailed = Boolean(error);
  }

  function updateInstructionTestFields() {
    const external = Boolean(instructionTest.value.trim());
    instructionQuiz.disabled = quizListFailed || external;
    instructionTest.disabled = Boolean(instructionQuiz.value);
    const key = quizListFailed ? 'instruction_quiz_load_error'
      : external || instructionQuiz.value ? 'instruction_one_test' : '';
    quizStatus.hidden = !key;
    quizStatus.textContent = key ? t('settings.' + key) : '';
  }

  function populateInstructionQuizzes(quizId) {
    instructionQuiz.replaceChildren(new Option(t('settings.no_instruction_quiz'), ''), ...instructionQuizzes
      .map(quiz => new Option(quiz.title, quiz.id)));
    if (quizId && !instructionQuizzes.some(quiz => quiz.id === quizId)) {
      instructionQuiz.add(new Option(t('settings.instruction_with_test'), quizId));
    }
    instructionQuiz.value = quizId || '';
    updateInstructionTestFields();
  }
  instructionQuiz.addEventListener('change', updateInstructionTestFields);
  instructionTest.addEventListener('input', updateInstructionTestFields);

  function fillSearchSuggestions() {
    if (!instrSearchList) return;

    instrSearchList.innerHTML = instructions.map(item =>
      `<option value="${escapeHtml(item.title)}"></option>`
    ).join('');
  }

  function renderInstrList() {
    const q = (instrSearch?.value || '').toLowerCase().trim();

    const list = instructions.filter(item => {
      if (!q) return true;

      return (
        (item.title || '').toLowerCase().includes(q) ||
        (item.description || '').toLowerCase().includes(q)
      );
    });

    if (!list.length) {
      instrList.innerHTML = `
        <div class="text-slate-400">
          ${getTranslation('common.no_instructions', 'Nėra instrukcijų')}
        </div>
      `;
      return;
    }

    instrList.innerHTML = list.map(item => `
      <div class="bg-slate-800 rounded-lg p-3 flex items-center justify-between" data-id="${escapeHtml(item.id)}">
        <div class="pr-4 min-w-0">
          <div class="font-semibold break-words">${escapeHtml(item.title)}</div>
          ${item.quizId || item.test ? `<span class="text-xs text-teal-300">${escapeHtml(t('settings.instruction_with_test'))}</span>` : ''}
          <div class="text-sm text-slate-400 break-words">${escapeHtml(item.description || '')}</div>
          <div class="text-xs text-slate-500 mt-1 uppercase">
            ${escapeHtml(item.lang)} · ${escapeHtml(item.type)} · ${escapeHtml(getModeLabel(item.transport_mode))}
          </div>
        </div>

        <div class="flex gap-2 shrink-0">
          ${canManageInstructions ? `<button class="edit-btn bg-yellow-600 px-2 py-1 rounded text-xs">✏️</button>` : ''}
          ${canManageInstructions ? `<button class="delete-btn bg-red-600 px-2 py-1 rounded text-xs">🗑</button>` : ''}
        </div>
      </div>
    `).join('');
  }

  function clearInstructionForm() {
    document.getElementById('title').value = '';
    document.getElementById('desc').value = '';
    document.getElementById('video').value = '';
    instructionTest.value = '';
    populateInstructionQuizzes(null);
    document.getElementById('pdf').value = '';
    document.getElementById('newsLink').value = '';
    document.getElementById('avoid').value = '';
    document.getElementById('load').value = '';
    document.getElementById('unload').value = '';
    document.getElementById('cargoAvoid').value = '';

    typeSelect.value = 'general';
    typeSelect.dispatchEvent(new Event('change'));
  }

  fillSearchSuggestions();
  renderInstrList();

  instrSearch?.addEventListener('input', renderInstrList);

  typeSelect.onchange = () => {
    const val = typeSelect.value;

    blocks.forEach(block => {
      block.classList.toggle('hidden', block.dataset.type !== val);
    });
  };

  typeSelect.dispatchEvent(new Event('change'));

  const uiLang = localStorage.getItem('lang') || profile?.lang || 'lt';
  langSelect.value = uiLang;
  populateInstructionQuizzes(null);

  if (editInstructionId) {
    const focusTest = sessionStorage.getItem('focusInstructionTest') === editInstructionId;
    sessionStorage.removeItem('focusInstructionTest');
    const item = instructions.find(x => String(x.id) === String(editInstructionId));

    if (item && item.transport_mode === instructionMode) {
      typeSelect.value = item.type || 'general';
      typeSelect.dispatchEvent(new Event('change'));

      langSelect.value = item.lang || 'lt';

      document.getElementById('title').value = item.title || '';
      document.getElementById('desc').value = item.description || '';

      document.getElementById('video').value = item.video || '';
      instructionTest.value = item.test || '';
      populateInstructionQuizzes(item.quizId);
      document.getElementById('pdf').value = item.pdf || '';

      document.getElementById('newsLink').value = item.link || '';
      document.getElementById('avoid').value = item.avoid || '';
      document.getElementById('load').value = item.load || '';
      document.getElementById('unload').value = item.unload || '';
      document.getElementById('cargoAvoid').value = item.avoid || '';
      if (focusTest && canManageInstructions) {
        const testField = instructionQuiz.disabled ? instructionTest : instructionQuiz;
        testField.focus();
      }
    } else {
      localStorage.removeItem('editInstructionId');
      editInstructionId = null;
    }
  }

  instrList.addEventListener('click', async (e) => {
    const card = e.target.closest('[data-id]');
    if (!card) return;

    const id = card.dataset.id;

    if (canManageInstructions && e.target.closest('.edit-btn')) {
      localStorage.setItem('editInstructionId', id);
      window.navigateTo('nustatymai');
      return;
    }

    if (canManageInstructions && e.target.closest('.delete-btn')) {
      const confirmed = confirm(
        getCurrentLang() === 'ru'
          ? 'Вы уверены, что хотите удалить инструкцию?'
          : getCurrentLang() === 'en'
            ? 'Are you sure you want to delete this instruction?'
            : 'Ar tikrai ištrinti instrukciją?'
      );

      if (!confirmed) return;

      const { error } = await supabase
        .from('instructions')
        .delete()
        .eq('id', id)
        .eq('transport_mode', instructionMode);

      if (error) {
        console.error('Instruction delete error:', error);
        alert(
          getCurrentLang() === 'ru'
            ? 'Не удалось удалить инструкцию'
            : getCurrentLang() === 'en'
              ? 'Failed to delete instruction'
              : 'Nepavyko ištrinti instrukcijos'
        );
        return;
      }

      await refreshInstructionsUi();
    }
  });

  document.getElementById('saveBtn')?.addEventListener('click', async () => {
    if (!canManageInstructions) return;

    const type = typeSelect.value;
    const title = document.getElementById('title').value.trim();
    const description = document.getElementById('desc').value.trim();

    if (!title || !description) {
      alert(
        getCurrentLang() === 'ru'
          ? 'Введите название и описание инструкции'
          : getCurrentLang() === 'en'
            ? 'Enter instruction title and description'
            : 'Įvesk instrukcijos pavadinimą ir aprašymą'
      );
      return;
    }

    const payload = {
      title,
      description,
      type,
      lang: langSelect.value || 'lt',
      transport_mode: instructionMode,
      video_url: document.getElementById('video').value.trim() || null,
      test_url: instructionTest.value.trim() || null,
      ...(instructionQuiz.value || instructions.find(item => String(item.id) === editInstructionId)?.quizId
        ? { quiz_id: instructionQuiz.value || null } : {}),
      pdf_url: document.getElementById('pdf').value.trim() || null,
      link_url: null,
      avoid_text: null,
      load_text: null,
      unload_text: null,
      updated_by: currentUser.id
    };

    if (type === 'news') {
      payload.link_url = document.getElementById('newsLink').value.trim() || null;
    }

    if (type === 'event') {
      payload.avoid_text = document.getElementById('avoid').value.trim() || null;
    }

    if (type === 'cargo') {
      payload.load_text = document.getElementById('load').value.trim() || null;
      payload.unload_text = document.getElementById('unload').value.trim() || null;
      payload.avoid_text = document.getElementById('cargoAvoid').value.trim() || null;
    }

    if (payload.quiz_id && payload.test_url) {
      alert(t('settings.instruction_one_test'));
      return;
    }
    let error;

    if (editInstructionId) {
      const result = await supabase
        .from('instructions')
        .update(payload)
        .eq('id', editInstructionId)
        .eq('transport_mode', instructionMode);

      error = result.error;
    } else {
      const result = await supabase
        .from('instructions')
        .insert({
          ...payload,
          created_by: currentUser.id
        });

      error = result.error;
    }

    if (error) {
      console.error('Instruction save error:', error);
      if (error.message === 'instruction_quiz_unavailable') {
        alert(t('settings.instruction_quiz_load_error'));
        return;
      }
      alert(
        getCurrentLang() === 'ru'
          ? 'Не удалось сохранить инструкцию'
          : getCurrentLang() === 'en'
            ? 'Failed to save instruction'
            : 'Nepavyko išsaugoti instrukcijos'
      );
      return;
    }

    localStorage.removeItem('editInstructionId');
    editInstructionId = null;

    clearInstructionForm();
    await refreshInstructionsUi();

    alert(
      getCurrentLang() === 'ru'
        ? 'Инструкция сохранена!'
        : getCurrentLang() === 'en'
          ? 'Instruction saved!'
          : 'Instrukcija išsaugota!'
    );
  });

  // ==========================================================
  // VADYBININKŲ VALDYMAS
  // ==========================================================

  let managers = [];
  let managerAccounts = null;
  let selectedManagerPark = 'car_transporter';

  const managerParks = [
    { value: 'car_transporter', label: 'Autovežiai' },
    { value: 'truck', label: 'Vilkikai' }
  ];

  function managerParkLabel(mode) {
    return managerParks.find(x => x.value === mode)?.label || mode;
  }

  function ensureManagersPanel() {
    if (!isAdmin) return null;

    let panel = document.getElementById('managersPanel');
    if (panel) return panel;

    panel = document.createElement('div');
    panel.id = 'managersPanel';
    panel.className =
      'bg-slate-900/60 p-5 rounded-2xl border border-slate-800 mt-6';

    const anchor =
      dashboardPanel ||
      instructionFormPanel ||
      document.getElementById('defectPhotosExportPanel');

    if (anchor?.parentElement) {
      anchor.insertAdjacentElement('afterend', panel);
    } else {
      document.body.appendChild(panel);
    }

    return panel;
  }

  async function loadManagers() {
    const [directory, accounts] = await Promise.all([
      supabase.from('managers').select('id, full_name, is_active, transport_mode, email').order('full_name', { ascending: true }),
      supabase.rpc('journey_manager_accounts')
    ]);
    if (directory.error) throw directory.error;
    managers = directory.data || [];
    managerAccounts = accounts.error ? null : new Map((accounts.data || []).map(row => [row.manager_id, row.email]));
  }

  function renderManagersPanel() {
    if (!isAdmin) return;

    const panel = ensureManagersPanel();
    if (!panel) return;

    const rows = managers.filter(
      x => x.transport_mode === selectedManagerPark
    );

    const active = rows.filter(x => x.is_active !== false);
    const hidden = rows.filter(x => x.is_active === false);

    function managerRow(manager) {
      const isActive = manager.is_active !== false;

      return `
        <div class="bg-slate-800 rounded-xl p-3 mb-2">
          <div class="font-semibold mb-2">
            ${escapeHtml(manager.full_name)}
          </div>

          <div class="flex flex-wrap items-center gap-2">
            <select
              class="manager-park bg-slate-700 rounded-lg p-2 text-sm"
              data-id="${escapeHtml(manager.id)}">

              ${managerParks.map(park => `
                <option value="${park.value}"
                  ${manager.transport_mode === park.value
                    ? 'selected' : ''}>
                  ${escapeHtml(park.label)}
                </option>
              `).join('')}
            </select>

            <button
              type="button"
              class="manager-toggle px-3 py-2 rounded-lg text-sm
                ${isActive
                  ? 'bg-yellow-600 hover:bg-yellow-700'
                  : 'bg-green-600 hover:bg-green-700'}"
              data-id="${escapeHtml(manager.id)}">

              ${isActive ? 'Paslėpti' : 'Aktyvuoti'}
            </button>
          </div>
          <form class="manager-notification mt-3" data-id="${escapeHtml(manager.id)}">
            <label class="block text-sm mb-1">
              ${escapeHtml(t('trip.cashManager.email'))}
              <input type="email" name="email" value="${escapeHtml(manager.email)}"
                class="mt-1 w-full bg-slate-700 rounded-lg p-2">
            </label>
            <button type="submit" class="bg-slate-700 rounded-lg px-3 py-2">${escapeHtml(t('trip.cashManager.saveEmail'))}</button>
            <p role="status" class="text-sm mt-1"></p>
          </form>
          ${managerAccounts ? `
            <form class="manager-account mt-3" data-id="${escapeHtml(manager.id)}">
              <label class="block text-sm mb-1">
                ${escapeHtml(t('trip.approval.managerEmail'))}
                <input type="email" name="email" value="${escapeHtml(managerAccounts.get(String(manager.id)))}"
                  class="mt-1 w-full bg-slate-700 rounded-lg p-2">
              </label>
              <button type="submit" class="bg-slate-700 rounded-lg px-3 py-2">
                ${escapeHtml(t('trip.approval.saveAccount'))}
              </button>
              <p role="status" class="text-sm mt-1"></p>
            </form>
          ` : ''}
        </div>
      `;
    }

    panel.innerHTML = `
      <h2 class="text-xl font-semibold mb-2">
        Vadybininkų valdymas
      </h2>

      <p class="text-sm text-slate-400 mb-4">
        Pasirinkite parką, pridėkite vadybininkus arba
        pakeiskite jų priskyrimą.
      </p>

      <label class="block text-sm mb-2">Parkas</label>

      <select id="managerParkFilter"
        class="w-full bg-slate-800 border border-slate-700
               rounded-xl p-3 mb-5">

        ${managerParks.map(park => `
          <option value="${park.value}"
            ${selectedManagerPark === park.value ? 'selected' : ''}>
            ${escapeHtml(park.label)}
          </option>
        `).join('')}
      </select>

      <div class="grid grid-cols-1 sm:grid-cols-[1fr_auto] gap-2 mb-5">

        <input id="managerNameInput"
          type="text"
          autocomplete="off"
          placeholder="Vadybininko vardas"
          class="w-full bg-slate-800 border border-slate-700
                 rounded-xl p-3">

        <button id="addManagerBtn" type="button"
          class="bg-blue-600 hover:bg-blue-700 rounded-xl
                 px-4 py-3 font-semibold">
          Pridėti vadybininką
        </button>
      </div>

      <div class="grid grid-cols-1 lg:grid-cols-2 gap-4">

        <div>
          <h3 class="font-semibold mb-3">
            Aktyvūs (${active.length})
          </h3>
          ${active.length
            ? active.map(managerRow).join('')
            : '<p class="text-slate-400">Aktyvių vadybininkų nėra</p>'}
        </div>

        <div>
          <h3 class="font-semibold mb-3">
            Paslėpti (${hidden.length})
          </h3>
          ${hidden.length
            ? hidden.map(managerRow).join('')
            : '<p class="text-slate-400">Paslėptų vadybininkų nėra</p>'}
        </div>
      </div>
    `;

    panel.querySelector('#managerParkFilter')
      ?.addEventListener('change', event => {
        selectedManagerPark = event.target.value;
        renderManagersPanel();
      });

    panel.querySelector('#addManagerBtn')
      ?.addEventListener('click', addManager);

    panel.querySelector('#managerNameInput')
      ?.addEventListener('keydown', event => {
        if (event.key === 'Enter') {
          event.preventDefault();
          addManager();
        }
      });

    panel.querySelectorAll('.manager-notification').forEach(form => {
      form.addEventListener('submit', async event => {
        event.preventDefault();
        const email = form.elements.email.value.trim() || null;
        const button = form.querySelector('button');
        const status = form.querySelector('[role="status"]');
        button.disabled = true;
        status.textContent = '';
        try {
          const { error } = await supabase.from('managers').update({ email }).eq('id', form.dataset.id).select('id').single();
          if (error) throw error;
          const manager = managers.find(row => String(row.id) === form.dataset.id);
          if (manager) manager.email = email;
          status.textContent = t('trip.cashManager.emailSaved');
        } catch {
          status.textContent = t('trip.cashManager.emailError');
        } finally {
          button.disabled = false;
        }
      });
    });

    panel.querySelectorAll('.manager-account').forEach(form => {
      form.addEventListener('submit', async event => {
        event.preventDefault();
        const email = form.elements.email.value.trim();
        const button = form.querySelector('button');
        const status = form.querySelector('[role="status"]');
        button.disabled = true;
        status.textContent = '';
        try {
          const { error } = await supabase.rpc('journey_set_manager_account', {
            p_manager_id: form.dataset.id, p_email: email
          });
          if (error) throw error;
          managerAccounts.set(form.dataset.id, email);
          status.textContent = t(email ? 'trip.approval.accountSaved' : 'trip.approval.accountRemoved');
        } catch (error) {
          status.textContent = t(error.message === 'journey_manager_account_missing'
            ? 'trip.approval.accountMissing' : 'trip.approval.accountError');
        } finally {
          button.disabled = false;
        }
      });
    });

    panel.querySelectorAll('.manager-park').forEach(select => {
      select.addEventListener('change', async event => {
        const id = event.target.dataset.id;
        const newPark = event.target.value;

        const manager = managers.find(
          x => String(x.id) === String(id)
        );

        if (!manager) return;

        const oldPark = manager.transport_mode;

        if (!confirm(
          `Pakeisti parką į ${managerParkLabel(newPark)}?`
        )) {
          event.target.value = oldPark;
          return;
        }

        const { error } = await supabase
          .from('managers')
          .update({ transport_mode: newPark })
          .eq('id', id);

        if (error) {
          alert(error.message || 'Nepavyko pakeisti parko');
          event.target.value = oldPark;
          return;
        }

        await refreshManagersUi();
      });
    });

    panel.querySelectorAll('.manager-toggle').forEach(button => {
      button.addEventListener('click', async () => {
        const id = button.dataset.id;

        const manager = managers.find(
          x => String(x.id) === String(id)
        );

        if (!manager) return;

        const newStatus = manager.is_active === false;

        if (!confirm(
          newStatus
            ? 'Aktyvuoti vadybininką?'
            : 'Paslėpti vadybininką?'
        )) return;

        const { error } = await supabase
          .from('managers')
          .update({ is_active: newStatus })
          .eq('id', id);

        if (error) {
          alert(error.message || 'Nepavyko pakeisti būsenos');
          return;
        }

        await refreshManagersUi();
      });
    });
  }

  async function refreshManagersUi() {
    if (!isAdmin) return;

    try {
      await loadManagers();
      renderManagersPanel();
    } catch (error) {
      console.error('Managers error:', error);
      const panel = ensureManagersPanel();

      if (panel) {
        panel.textContent =
          'Nepavyko užkrauti vadybininkų: ' +
          (error.message || 'Nežinoma klaida');
      }
    }
  }

  async function addManager() {
    if (!isAdmin) return;

    const input = document.getElementById('managerNameInput');
    const fullName = String(input?.value || '').trim();

    if (!fullName) {
      alert('Įveskite vadybininko vardą');
      input?.focus();
      return;
    }

    const { error } = await supabase
      .from('managers')
      .insert({
        full_name: fullName,
        transport_mode: selectedManagerPark,
        is_active: true,
        created_by: currentUser.id
      });

    if (error) {
      alert(error.message || 'Nepavyko pridėti vadybininko');
      return;
    }

    await refreshManagersUi();
  }

  if (isAdmin) {
    await refreshManagersUi();
  }

  // ==========================================================
  // DASHBOARD PAVEIKSLĖLIAI
  // ==========================================================

  let dashboardImages = [];

  function getDashboardImageUrl(img) {
    if (img?.image_url) return img.image_url;

    if (img?.file_path) {
      const { data } = supabase
        .storage
        .from('dashboard-images')
        .getPublicUrl(img.file_path);

      return data?.publicUrl || '';
    }

    return '';
  }

  async function loadDashboardImages() {
    if (!isAdmin) return;

    const { data, error } = await supabase
      .from('dashboard_images')
      .select('id, image_url, file_path, title, sort_order, is_active, created_at')
      .eq('is_active', true)
      .eq('transport_mode', transportMode)
      .order('sort_order', { ascending: true })
      .order('created_at', { ascending: false })
      .limit(3);

    if (error) {
      console.error('Dashboard images load error:', error);
      dashboardImages = [];
      return;
    }

    dashboardImages = data || [];
  }

  function renderDashboardPreview() {
    const preview = document.getElementById('dashboardPreview');
    if (!preview) return;

    if (!dashboardImages.length) {
      preview.innerHTML = `
        <div class="text-slate-400 text-sm">
          Dashboard paveikslėlių nėra
        </div>
      `;
      return;
    }

    preview.innerHTML = dashboardImages.map(img => {
      const imageUrl = getDashboardImageUrl(img);

      if (!imageUrl) return '';

      return `
        <div class="bg-slate-800 rounded-xl overflow-hidden border border-slate-700">
          <img
            src="${imageUrl}"
            class="w-full h-auto block select-none pointer-events-none"
            draggable="false"
            alt=""
          >
        </div>
      `;
    }).join('');
  }

  function getSafeFileName(fileName) {
    return String(fileName || 'dashboard.jpg')
      .toLowerCase()
      .replace(/[^a-z0-9._-]+/g, '-')
      .replace(/-+/g, '-')
      .replace(/^-|-$/g, '') || 'dashboard.jpg';
  }

  // ==========================================================
  // SAUGUS DASHBOARD PAVEIKSLĖLIŲ IŠSAUGOJIMAS
  // ==========================================================

  await loadDashboardImages();
  renderDashboardPreview();

  document.getElementById('saveDashboardImages')?.addEventListener('click', async () => {
    if (!isAdmin) return;

    const input = document.getElementById('dashboardUpload');
    const files = Array.from(input?.files || []);

    if (!files.length) {
      alert('Pasirinkite JPEG paveikslėlius');
      return;
    }

    if (files.length > 3) {
      alert('Galima įkelti iki 3 paveikslėlių');
      return;
    }

    const invalidFile = files.find(file => {
      const name = file.name.toLowerCase();
      return !file.type.includes('jpeg') &&
        !name.endsWith('.jpg') &&
        !name.endsWith('.jpeg');
    });

    if (invalidFile) {
      alert('Galima kelti tik JPG / JPEG failus');
      return;
    }

    const saveBtn = document.getElementById('saveDashboardImages');
    const originalText = saveBtn?.textContent || 'Išsaugoti';

    const oldImages = dashboardImages.map(img => ({ ...img }));
    const uploadedPaths = [];
    let newRowsSaved = false;

    if (saveBtn) {
      saveBtn.disabled = true;
      saveBtn.textContent = 'Saugoma...';
    }

    try {
      const rows = [];

      // Pirma įkeliami visi nauji failai.
      for (const [index, file] of files.entries()) {
        const safeName = getSafeFileName(file.name);

        const uniquePart =
          Date.now() + '-' +
          Math.random().toString(36).slice(2, 10);

        const filePath =
          `${currentUser.id}/${transportMode}/${uniquePart}-${index}-${safeName}`;

        const { error: uploadError } = await supabase
          .storage
          .from('dashboard-images')
          .upload(filePath, file, {
            cacheControl: '3600',
            contentType: file.type || 'image/jpeg',
            upsert: false
          });

        if (uploadError) {
          throw new Error('Storage: ' + uploadError.message);
        }

        uploadedPaths.push(filePath);

        const { data: publicData } = supabase
          .storage
          .from('dashboard-images')
          .getPublicUrl(filePath);

        rows.push({
          image_url: publicData?.publicUrl || null,
          file_path: filePath,
          title: `Dashboard ${index + 1}`,
          sort_order: index,
          is_active: true,
          transport_mode: transportMode,
          created_by: currentUser.id
        });
      }

      // Nauji įrašai išsaugomi duomenų bazėje.
      const { error: insertError } = await supabase
        .from('dashboard_images')
        .insert(rows);

      if (insertError) {
        throw new Error('Duomenų bazė: ' + insertError.message);
      }

      newRowsSaved = true;

      // Šalinami tik ankstesni pasirinkto parko įrašai.
      const oldIds = oldImages
        .map(img => img.id)
        .filter(Boolean);

      let oldRowsDeleted = true;

      if (oldIds.length) {
        const { error: deleteError } = await supabase
          .from('dashboard_images')
          .delete()
          .in('id', oldIds)
          .eq('transport_mode', transportMode);

        if (deleteError) {
          oldRowsDeleted = false;
          console.error(
            'Senų dashboard įrašų trynimo klaida:',
            deleteError
          );
        }
      }

      // Senieji failai šalinami tik sėkmingai pašalinus DB įrašus.
      if (oldRowsDeleted) {
        const oldPaths = oldImages
          .map(img => img.file_path)
          .filter(Boolean);

        if (oldPaths.length) {
          const { error: removeError } = await supabase
            .storage
            .from('dashboard-images')
            .remove(oldPaths);

          if (removeError) {
            console.warn(
              'Senų Storage failų pašalinti nepavyko:',
              removeError
            );
          }
        }
      }

      if (input) input.value = '';

      await loadDashboardImages();
      renderDashboardPreview();

      if (!oldRowsDeleted) {
        alert(
          'Nauji paveikslėliai išsaugoti, bet senų įrašų ' +
          'nepavyko pašalinti. Patikrinkite Console.'
        );
      } else {
        alert('Dashboard atnaujintas!');
      }

      await window.navigateTo('dashboard');

    } catch (err) {
      console.error('Dashboard save error:', err);

      if (!newRowsSaved && uploadedPaths.length) {
        const { error: cleanupError } = await supabase
          .storage
          .from('dashboard-images')
          .remove(uploadedPaths);

        if (cleanupError) {
          console.warn(
            'Nepavyko išvalyti nepanaudotų failų:',
            cleanupError
          );
        }
      }

      alert(
        'Nepavyko išsaugoti paveikslėlių:\n\n' +
        (err?.message || 'Nežinoma klaida')
      );

    } finally {
      if (saveBtn) {
        saveBtn.disabled = false;
        saveBtn.textContent = originalText;
      }
    }
  });

  // ==========================================================
  // DEFEKTŲ NUOTRAUKŲ EKSPORTAS
  // ==========================================================

  const defectPhotosExportPanel = document.getElementById('defectPhotosExportPanel');
  const defectPhotosExportStats = document.getElementById('defectPhotosExportStats');
  const defectPhotosExportMessage = document.getElementById('defectPhotosExportMessage');
  const refreshDefectPhotosExportBtn = document.getElementById('refreshDefectPhotosExport');
  const downloadDefectPhotosZipBtn = document.getElementById('downloadDefectPhotosZip');
  const markLastDefectPhotosExportedBtn = document.getElementById('markLastDefectPhotosExported');
  const deleteExportedDefectPhotosBtn = document.getElementById('deleteExportedDefectPhotos');

  const DEFECT_PHOTOS_BUCKET = 'defect-photos';
  const LAST_EXPORT_IDS_KEY = 'lastDefectPhotoExportIds';

  let lastExportedPhotoIds = [];

  if (!isAdmin) {
    defectPhotosExportPanel?.classList.add('hidden');
  }

  function setExportMessage(message, type = 'info') {
    if (!defectPhotosExportMessage) return;

    defectPhotosExportMessage.textContent = message || '';
    defectPhotosExportMessage.classList.remove(
      'text-slate-400',
      'text-green-400',
      'text-red-400',
      'text-yellow-400'
    );

    if (type === 'success') {
      defectPhotosExportMessage.classList.add('text-green-400');
    } else if (type === 'error') {
      defectPhotosExportMessage.classList.add('text-red-400');
    } else if (type === 'warning') {
      defectPhotosExportMessage.classList.add('text-yellow-400');
    } else {
      defectPhotosExportMessage.classList.add('text-slate-400');
    }
  }

  function setButtonsDisabled(buttons, disabled) {
    buttons.forEach(button => {
      if (!button) return;
      button.disabled = disabled;
      button.classList.toggle('opacity-60', disabled);
      button.classList.toggle('cursor-not-allowed', disabled);
    });
  }

  function chunkArray(items, size) {
    const chunks = [];

    for (let i = 0; i < items.length; i += size) {
      chunks.push(items.slice(i, i + size));
    }

    return chunks;
  }

  function safeFilePart(value, fallback = 'nezinoma') {
    return String(value || fallback)
      .normalize('NFD')
      .replace(/[\u0300-\u036f]/g, '')
      .replace(/[^a-zA-Z0-9._-]+/g, '-')
      .replace(/-+/g, '-')
      .replace(/^-|-$/g, '') || fallback;
  }

  function formatDateFolder(value) {
    const date = value ? new Date(value) : new Date();

    if (Number.isNaN(date.getTime())) {
      return new Date().toISOString().slice(0, 10);
    }

    return date.toISOString().slice(0, 10);
  }

  function createDownload(blob, fileName) {
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');

    link.href = url;
    link.download = fileName;
    document.body.appendChild(link);
    link.click();
    link.remove();

    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }

  async function loadJsZip() {
    if (window.JSZip) return window.JSZip;

    await new Promise((resolve, reject) => {
      const existingScript = document.querySelector('script[data-jszip="true"]');

      if (existingScript) {
        existingScript.addEventListener('load', resolve, { once: true });
        existingScript.addEventListener('error', reject, { once: true });
        return;
      }

      const script = document.createElement('script');
      script.src = 'https://cdn.jsdelivr.net/npm/jszip@3.10.1/dist/jszip.min.js';
      script.async = true;
      script.dataset.jszip = 'true';
      script.onload = resolve;
      script.onerror = () => reject(new Error('Nepavyko užkrauti ZIP bibliotekos'));
      document.head.appendChild(script);
    });

    return window.JSZip;
  }

  async function loadDefectRows(defectIds) {
    const uniqueIds = [...new Set((defectIds || []).filter(Boolean))];

    if (!uniqueIds.length) return new Map();

    const map = new Map();

    for (const idsChunk of chunkArray(uniqueIds, 100)) {
      const { data, error } = await supabase
        .from('defects')
        .select('id, cmr_number, truck_number, driver_name, created_at')
        .in('id', idsChunk);

      if (error) {
        console.warn('Defects load for export skipped:', error);
        continue;
      }

      (data || []).forEach(row => map.set(row.id, row));
    }

    return map;
  }

  async function loadPhotosForExport({ exported = false } = {}) {
    let query = supabase
      .from('defect_photos')
      .select('id, defect_id, category, file_path, file_name, mime_type, size_bytes, created_at, exported_to_sharepoint, deleted_after_export')
      .eq('deleted_after_export', false)
      .order('created_at', { ascending: true })
      .limit(1000);

    if (exported) {
      query = query.eq('exported_to_sharepoint', true);
    } else {
      query = query.eq('exported_to_sharepoint', false);
    }

    const { data, error } = await query;

    if (error) throw error;

    return data || [];
  }

  async function updateDefectPhotosExportStats() {
    if (!isAdmin || !defectPhotosExportStats) return;

    try {
      const [
        { count: notExportedCount, error: notExportedError },
        { count: exportedCount, error: exportedError }
      ] = await Promise.all([
        supabase
          .from('defect_photos')
          .select('id', { count: 'exact', head: true })
          .eq('exported_to_sharepoint', false)
          .eq('deleted_after_export', false),
        supabase
          .from('defect_photos')
          .select('id', { count: 'exact', head: true })
          .eq('exported_to_sharepoint', true)
          .eq('deleted_after_export', false)
      ]);

      if (notExportedError) throw notExportedError;
      if (exportedError) throw exportedError;

      defectPhotosExportStats.innerHTML = `
        <div class="grid grid-cols-1 sm:grid-cols-2 gap-2">
          <div>
            <span class="text-slate-400">Neperkeltos nuotraukos:</span>
            <b>${notExportedCount || 0}</b>
          </div>
          <div>
            <span class="text-slate-400">Pažymėtos kaip perkeltos, bet dar Storage:</span>
            <b>${exportedCount || 0}</b>
          </div>
        </div>
      `;

    } catch (err) {
      console.error('Export stats error:', err);
      defectPhotosExportStats.textContent =
        'Nepavyko suskaičiuoti defektų nuotraukų.';
    }
  }

  async function downloadDefectPhotosZip() {
    if (!isAdmin) return;

    setButtonsDisabled([
      refreshDefectPhotosExportBtn,
      downloadDefectPhotosZipBtn,
      markLastDefectPhotosExportedBtn,
      deleteExportedDefectPhotosBtn
    ], true);

    setExportMessage('Ruošiamas ZIP failas...', 'info');

    try {
      const photos = await loadPhotosForExport({ exported: false });

      if (!photos.length) {
        setExportMessage(
          'Nėra neperkeltų defektų nuotraukų.',
          'warning'
        );
        return;
      }

      const JSZip = await loadJsZip();
      const zip = new JSZip();
      const defectsMap = await loadDefectRows(
        photos.map(photo => photo.defect_id)
      );
      const usedNames = new Map();
      const successfulIds = [];
      const failed = [];

      for (const [index, photo] of photos.entries()) {
        setExportMessage(
          `Atsisiunčiama ${index + 1} iš ${photos.length}...`,
          'info'
        );

        if (!photo.file_path) {
          failed.push(`${photo.id}: nėra file_path`);
          continue;
        }

        const { data: blob, error: downloadError } = await supabase
          .storage
          .from(DEFECT_PHOTOS_BUCKET)
          .download(photo.file_path);

        if (downloadError || !blob) {
          console.error(
            'Defect photo download error:',
            photo,
            downloadError
          );

          failed.push(
            `${photo.file_name || photo.file_path}: ` +
            `${downloadError?.message || 'nepavyko atsisiųsti'}`
          );
          continue;
        }

        const defect = defectsMap.get(photo.defect_id) || {};
        const dateFolder = formatDateFolder(
          defect.created_at || photo.created_at
        );
        const cmr = safeFilePart(defect.cmr_number, 'be-cmr');
        const truck = safeFilePart(defect.truck_number, 'be-vilkiko');

        const defectFolder =
          `${dateFolder}/${cmr}_${truck}_${safeFilePart(photo.defect_id, 'defektas')}`;

        const originalName = safeFilePart(
          photo.file_name ||
          photo.file_path.split('/').pop() ||
          'photo.jpg',
          'photo.jpg'
        );

        const category = safeFilePart(
          photo.category || 'foto',
          'foto'
        );

        const baseName =
          `${defectFolder}/${category}_${originalName}`;

        const usedCount = usedNames.get(baseName) || 0;

        const finalName = usedCount
          ? baseName.replace(/(\.[^.]+)?$/, `_${usedCount}$1`)
          : baseName;

        usedNames.set(baseName, usedCount + 1);
        zip.file(finalName, blob);
        successfulIds.push(photo.id);
      }

      if (!successfulIds.length) {
        setExportMessage(
          'Nepavyko atsisiųsti nė vienos nuotraukos. ' +
          'Patikrink Storage teises arba bucket pavadinimą.',
          'error'
        );
        return;
      }

      setExportMessage('Kuriamas ZIP failas...', 'info');

      const zipBlob = await zip.generateAsync({ type: 'blob' });
      const fileName =
        `defektu-nuotraukos-${new Date().toISOString().slice(0, 10)}.zip`;

      createDownload(zipBlob, fileName);

      lastExportedPhotoIds = successfulIds;
      localStorage.setItem(
        LAST_EXPORT_IDS_KEY,
        JSON.stringify(successfulIds)
      );

      const message = [
        `ZIP paruoštas: ${fileName}`,
        `Nuotraukų ZIP faile: ${successfulIds.length}`,
        failed.length
          ? `Nepavyko atsisiųsti: ${failed.length}`
          : '',
        'Įkelk ZIP arba išarchyvuotas nuotraukas į SharePoint, tada spausk „Pažymėti paskutinį ZIP kaip perkeltą“.'
      ].filter(Boolean).join('\n');

      setExportMessage(
        message,
        failed.length ? 'warning' : 'success'
      );

    } catch (err) {
      console.error('Defect photos ZIP export error:', err);
      setExportMessage(
        err?.message || 'Nepavyko sukurti ZIP failo.',
        'error'
      );

    } finally {
      setButtonsDisabled([
        refreshDefectPhotosExportBtn,
        downloadDefectPhotosZipBtn,
        markLastDefectPhotosExportedBtn,
        deleteExportedDefectPhotosBtn
      ], false);

      await updateDefectPhotosExportStats();
    }
  }

  async function markLastDefectPhotosExported() {
    if (!isAdmin) return;

    const storedIds = JSON.parse(
      localStorage.getItem(LAST_EXPORT_IDS_KEY) || '[]'
    );

    const ids = lastExportedPhotoIds.length
      ? lastExportedPhotoIds
      : storedIds;

    if (!ids.length) {
      alert(
        'Pirma atsisiųsk ZIP failą. Tada galėsi pažymėti nuotraukas kaip perkeltas.'
      );
      return;
    }

    const confirmed = confirm(
      `Pažymėti ${ids.length} paskutinio ZIP nuotraukų kaip perkeltas į SharePoint?`
    );

    if (!confirmed) return;

    setButtonsDisabled([
      refreshDefectPhotosExportBtn,
      downloadDefectPhotosZipBtn,
      markLastDefectPhotosExportedBtn,
      deleteExportedDefectPhotosBtn
    ], true);

    setExportMessage('Žymima kaip perkelta...', 'info');

    try {
      for (const idsChunk of chunkArray(ids, 100)) {
        const { error } = await supabase
          .from('defect_photos')
          .update({
            exported_to_sharepoint: true,
            exported_to_sharepoint_at: new Date().toISOString()
          })
          .in('id', idsChunk);

        if (error) throw error;
      }

      localStorage.removeItem(LAST_EXPORT_IDS_KEY);
      lastExportedPhotoIds = [];

      setExportMessage(
        'Nuotraukos pažymėtos kaip perkeltos į SharePoint.',
        'success'
      );

    } catch (err) {
      console.error('Mark exported error:', err);
      setExportMessage(
        err?.message || 'Nepavyko pažymėti kaip perkeltų.',
        'error'
      );

    } finally {
      setButtonsDisabled([
        refreshDefectPhotosExportBtn,
        downloadDefectPhotosZipBtn,
        markLastDefectPhotosExportedBtn,
        deleteExportedDefectPhotosBtn
      ], false);

      await updateDefectPhotosExportStats();
    }
  }

  async function deleteExportedDefectPhotos() {
    if (!isAdmin) return;

    const photos = await loadPhotosForExport({ exported: true });

    if (!photos.length) {
      setExportMessage(
        'Nėra perkeltų nuotraukų, kurias būtų galima ištrinti iš Storage.',
        'warning'
      );
      return;
    }

    const confirmed = confirm(
      `Bus ištrinta ${photos.length} nuotraukų iš Supabase Storage.\n\n` +
      'Prieš tęsiant įsitikink, kad jos jau įkeltos į SharePoint. Tęsti?'
    );

    if (!confirmed) return;

    setButtonsDisabled([
      refreshDefectPhotosExportBtn,
      downloadDefectPhotosZipBtn,
      markLastDefectPhotosExportedBtn,
      deleteExportedDefectPhotosBtn
    ], true);

    setExportMessage('Trinama iš Supabase Storage...', 'info');

    try {
      const filePaths = photos
        .map(photo => photo.file_path)
        .filter(Boolean);

      for (const pathsChunk of chunkArray(filePaths, 100)) {
        const { error } = await supabase
          .storage
          .from(DEFECT_PHOTOS_BUCKET)
          .remove(pathsChunk);

        if (error) throw error;
      }

      for (const idsChunk of chunkArray(
        photos.map(photo => photo.id),
        100
      )) {
        const { error } = await supabase
          .from('defect_photos')
          .update({
            deleted_after_export: true,
            deleted_after_export_at: new Date().toISOString()
          })
          .in('id', idsChunk);

        if (error) throw error;
      }

      setExportMessage(
        'Perkeltos nuotraukos ištrintos iš Supabase Storage.',
        'success'
      );

    } catch (err) {
      console.error('Delete exported photos error:', err);
      setExportMessage(
        err?.message || 'Nepavyko ištrinti nuotraukų iš Storage.',
        'error'
      );

    } finally {
      setButtonsDisabled([
        refreshDefectPhotosExportBtn,
        downloadDefectPhotosZipBtn,
        markLastDefectPhotosExportedBtn,
        deleteExportedDefectPhotosBtn
      ], false);

      await updateDefectPhotosExportStats();
    }
  }

  if (isAdmin) {
    refreshDefectPhotosExportBtn?.addEventListener(
      'click',
      updateDefectPhotosExportStats
    );

    downloadDefectPhotosZipBtn?.addEventListener(
      'click',
      downloadDefectPhotosZip
    );

    markLastDefectPhotosExportedBtn?.addEventListener(
      'click',
      markLastDefectPhotosExported
    );

    deleteExportedDefectPhotosBtn?.addEventListener(
      'click',
      deleteExportedDefectPhotos
    );

    await updateDefectPhotosExportStats();
  }
}
