export function initInstructionQuizRegister({ supabase, mode, tx, confirmModal, onAssigned, onRecorded }) {
  const form = document.getElementById('verifiedQuizForm');
  const status = form.querySelector('[data-verified-status]');
  const skips = document.getElementById('instructionQuizSkips');
  const rows = skips.querySelector('[data-skip-rows]');
  const skipStatus = skips.querySelector('[data-skip-status]');
  const previous = skips.querySelector('[data-skip-prev]');
  const next = skips.querySelector('[data-skip-next]');
  const date = new Intl.DateTimeFormat(document.documentElement.lang || 'lt', {
    dateStyle: 'medium', timeZone: 'Europe/Vilnius'
  });
  let page = 0;
  let request = 0;

  function populate(drivers, instructions) {
    const today = new Intl.DateTimeFormat('sv-SE', { timeZone: 'Europe/Vilnius' }).format(new Date());
    form.elements.completedOn.max = today;
    form.elements.driver.replaceChildren(new Option('—', ''), ...drivers.map(driver =>
      new Option(driver.full_name || driver.email || driver.id, driver.id)));
    form.elements.instruction.replaceChildren(new Option('—', ''), ...instructions.filter(item => item.quizId || item.test.trim()).map(item =>
      new Option(item.title, item.id)));
  }

  form.addEventListener('submit', async event => {
    event.preventDefault();
    const save = form.querySelector('button[type="submit"]');
    if (save.disabled) return;
    save.disabled = true;
    status.textContent = '';
    try {
      const { error } = await supabase.rpc('instruction_quiz_record', {
        p_mode: mode, p_instruction_id: form.elements.instruction.value, p_driver_id: form.elements.driver.value,
        p_completed_on: form.elements.completedOn.value, p_score: form.elements.score.value.trim() || null
      });
      if (error) throw error;
      form.reset();
      status.textContent = tx('instruction_quiz.recorded', 'Rezultatas įregistruotas.');
      void onRecorded();
    } catch (error) {
      console.error('Instruction quiz record error:', error);
      status.textContent = tx('instruction_quiz.record_error', 'Nepavyko įregistruoti rezultato.');
    } finally {
      save.disabled = false;
    }
  });

  async function assign(entry, button) {
    button.disabled = true;
    try {
      if (!await confirmModal({
        title: tx('instruction_quiz.assign', 'Priskirti užduotį'),
        message: entry.driver_name + ' · ' + entry.task_title
      })) return;
      const { data, error } = await supabase.rpc('instruction_quiz_force_assignment', {
        p_skip_id: entry.id, p_mode: mode
      });
      if (error || !data) throw error || new Error('assignment unavailable');
      await Promise.all([loadSkips(), onAssigned()]);
    } catch (error) {
      console.error('Instruction quiz override error:', error);
      skipStatus.textContent = tx('instruction_quiz.assign_error', 'Nepavyko priskirti užduoties. Patikrinkite, ar vairuotojas aktyvus ir testas vis dar galioja.');
    } finally {
      button.disabled = false;
    }
  }

  function renderRow(entry) {
    const row = document.createElement('tr');
    row.className = 'border-t border-slate-700';
    for (const value of [
      entry.driver_name, entry.instruction_title, date.format(new Date(entry.completed_at)), date.format(new Date(entry.skipped_at))
    ]) {
      const cell = row.insertCell();
      cell.className = 'p-2';
      cell.textContent = value;
    }
    const cell = row.insertCell();
    cell.className = 'p-2';
    if (entry.assigned_at) {
      cell.textContent = tx('instruction_quiz.assigned', 'Priskirta') + ' · ' + date.format(new Date(entry.assigned_at));
      return row;
    }
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'rounded-lg bg-slate-700 px-3 py-2 disabled:opacity-50';
    button.textContent = tx('instruction_quiz.assign', 'Priskirti užduotį');
    button.addEventListener('click', () => void assign(entry, button));
    cell.append(button);
    return row;
  }

  async function loadSkips() {
    const current = ++request;
    previous.disabled = next.disabled = true;
    skipStatus.textContent = tx('instruction_quiz.loading_register', 'Įkeliamas registras…');
    try {
      const { data, error } = await supabase.rpc('instruction_quiz_skip_list', { p_mode: mode }).range(page * 25, page * 25 + 25);
      if (current !== request) return;
      if (error) throw error;
      rows.replaceChildren(...data.slice(0, 25).map(renderRow));
      skipStatus.textContent = data.length ? '' : tx('instruction_quiz.no_skips', 'Praleistų priskyrimų nėra.');
      previous.disabled = page === 0;
      next.disabled = data.length <= 25;
    } catch (error) {
      if (current !== request) return;
      console.error('Instruction quiz skip register error:', error);
      rows.replaceChildren();
      skipStatus.textContent = tx('instruction_quiz.register_error', 'Nepavyko įkelti registro.');
      previous.disabled = page === 0;
    }
  }
  skips.classList.remove('hidden');
  skips.addEventListener('toggle', () => { if (skips.open) void loadSkips(); });
  previous.addEventListener('click', () => { page--; void loadSkips(); });
  next.addEventListener('click', () => { page++; void loadSkips(); });
  return {
    populate,
    refreshSkips: () => { page = 0; if (skips.open) void loadSkips(); }
  };
}
