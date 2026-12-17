import { removeReportPhotos, uploadReportPhotos } from './report-photos.js';

const fieldClass = 'block w-full p-2 rounded-lg bg-slate-800 border border-slate-600';
const buttonClass = 'rounded-lg bg-slate-700 px-3 py-2';
const imageType = /^image\/(jpeg|png|webp|heic|heif|avif)$/i;

function element(tag, text = '', className = '') {
  const node = document.createElement(tag);
  node.textContent = text;
  node.className = className;
  return node;
}

function button(text, action) {
  const node = element('button', text, buttonClass);
  node.type = 'button';
  node.addEventListener('click', action);
  return node;
}

function field(label, control) {
  const node = element('label', label, 'block');
  node.append(control);
  return node;
}

function questionEditor(sequence, removeQuestion, source) {
  const node = element('fieldset', '', 'quiz-question space-y-3');
  const legend = element('legend', '', 'quiz-question-legend');
  const text = element('textarea', '', fieldClass + ' quiz-question-text');
  text.required = true;
  text.maxLength = 600;
  text.rows = 2;
  const image = element('input', '', fieldClass);
  image.type = 'file';
  image.accept = 'image/jpeg,image/png,image/webp,image/heic,image/heif,image/avif';
  let sourceImage = source?.image ?? null;
  const removeSourceImage = button('Pašalinti esamą paveikslėlį', () => {
    sourceImage = null;
    removeSourceImage.hidden = true;
    node.dispatchEvent(new Event('input', { bubbles: true }));
  });
  removeSourceImage.hidden = !sourceImage;
  const kind = element('select', '', fieldClass);
  kind.add(new Option('Vienas teisingas atsakymas', 'single'));
  kind.add(new Option('Keli teisingi atsakymai', 'multiple'));
  const answers = element('div', '', 'space-y-2');
  const options = [];
  const addOption = button('Pridėti atsakymo variantą', () => appendOption());
  const remove = button('Pašalinti klausimą', () => removeQuestion(editor));

  function updateOptions() {
    options.forEach((option, index) => {
      option.correct.type = kind.value === 'single' ? 'radio' : 'checkbox';
      option.correct.setAttribute('aria-label', 'Teisingas variantas ' + (index + 1));
      option.text.setAttribute('aria-label', 'Atsakymo variantas ' + (index + 1));
      option.remove.disabled = options.length <= 2;
    });
    addOption.disabled = options.length >= 10;
  }

  function appendOption(value = '', checked = false) {
    const row = element('div', '', 'flex items-center gap-2');
    const text = element('input', '', fieldClass);
    text.required = true;
    text.maxLength = 300;
    text.value = value;
    const correct = element('input');
    correct.name = 'correct-' + sequence;
    const option = { text, correct, remove: button('Pašalinti', () => {
      if (options.length <= 2) return;
      options.splice(options.indexOf(option), 1);
      row.remove();
      updateOptions();
      node.dispatchEvent(new Event('input', { bubbles: true }));
    }) };
    options.push(option);
    row.append(correct, text, option.remove);
    answers.append(row);
    updateOptions();
    correct.checked = checked;
  }
  text.value = source?.text ?? '';
  kind.value = source?.kind ?? 'single';
  (source?.options ?? ['', '']).forEach((value, index) => appendOption(value, source?.correct.includes(index)));
  kind.addEventListener('change', () => {
    options.forEach(option => { option.correct.checked = false; });
    updateOptions();
  });
  const prompt = field('Klausimas', text);
  prompt.classList.add('quiz-question-prompt');
  const actions = element('div', '', 'flex flex-wrap gap-2');
  actions.append(addOption, remove);
  node.append(legend, prompt, field('Atsakymo tipas', kind), field('Paveikslėlis (nebūtina)', image),
    removeSourceImage, element('p', 'Pažymėkite teisingus atsakymus.', 'text-sm text-slate-300'), answers, actions);
  const editor = {
    node, remove,
    setNumber: number => { legend.textContent = 'Klausimas ' + number; },
    data: () => ({
      text: text.value.trim(), kind: kind.value, file: image.files?.[0], sourceImage,
      options: options.map(option => option.text.value.trim()),
      correct: options.flatMap((option, index) => option.correct.checked ? [index] : [])
    })
  };
  return editor;
}

export function initTaskQuizzes({ supabase, user, mode, canCreate, confirmModal, tx, onCompleted }) {
  const dialog = document.getElementById('taskQuizDialog');
  const dialogForm = dialog.querySelector('form');
  const dialogQuestions = dialog.querySelector('[data-quiz-questions]');
  const dialogStatus = dialog.querySelector('[data-quiz-status]');
  const dialogTitle = dialog.querySelector('h2');
  const submit = dialogForm.querySelector('button[type="submit"]');
  const close = dialog.querySelector('[data-quiz-close]');
  const bucket = supabase.storage.from('task-quiz-images');
  const date = new Intl.DateTimeFormat(document.documentElement.lang || 'lt', {
    dateStyle: 'medium', timeStyle: 'short', timeZone: 'Europe/Vilnius'
  });
  const score = row => row.correct_count + '/' + row.question_count;
  let taskId, openRequest = 0, answering = false;

  async function rpc(name, args) {
    const { data, error } = await supabase.rpc(name, args);
    if (error) throw error;
    return data;
  }

  function showResult(result) {
    dialogQuestions.replaceChildren();
    submit.hidden = true;
    dialogStatus.textContent = tx('tasks.quiz_result', 'Testo rezultatas') + ' ' + score(result) + ' · ' + date.format(new Date(result.submitted_at));
  }

  close.addEventListener('click', () => dialog.close());
  dialog.addEventListener('close', () => { openRequest++; taskId = undefined; });
  dialog.addEventListener('cancel', event => { if (answering) event.preventDefault(); });

  async function open(id) {
    if (answering) return;
    const request = ++openRequest;
    taskId = id;
    dialogTitle.textContent = 'Testas';
    dialogQuestions.replaceChildren();
    submit.hidden = true;
    dialogStatus.textContent = 'Įkeliamas testas…';
    if (!dialog.open) dialog.showModal();
    try {
      const quiz = await rpc('task_quiz_open', { p_task_id: id });
      if (!quiz) throw new Error('quiz unavailable');
      if (request !== openRequest || !dialog.open) return;
      dialogTitle.textContent = quiz.title;
      if (quiz.result) {
        showResult(quiz.result);
        return;
      }
      const paths = [...new Set(quiz.questions.map(question => question.image).filter(Boolean))];
      const images = new Map();
      if (paths.length) {
        const { data, error } = await bucket.createSignedUrls(paths, 3600);
        if (error || data.some(image => !image.signedUrl)) throw error || new Error('image unavailable');
        data.forEach(image => images.set(image.path, image.signedUrl));
        if (paths.some(path => !images.has(path))) throw new Error('image unavailable');
      }
      if (request !== openRequest || !dialog.open) return;
      dialogStatus.textContent = '';
      quiz.questions.forEach((question, index) => {
        const block = element('fieldset', '', 'space-y-2 rounded-lg border border-slate-600 p-3');
        block.disabled = !quiz.can_submit;
        block.append(element('legend', (index + 1) + '. ' + question.text, 'font-semibold'));
        if (question.image) {
          const image = element('img', '', 'max-h-80 max-w-full rounded-lg object-contain');
          image.src = images.get(question.image);
          image.alt = 'Klausimo paveikslėlis';
          block.append(image);
        }
        block.append(element('p', question.kind === 'single' ? 'Pasirinkite vieną atsakymą.' : 'Pasirinkite visus teisingus atsakymus.',
          'text-sm text-slate-300'));
        question.options.forEach((option, optionIndex) => {
          const label = element('label', '', 'flex items-start gap-2');
          const input = element('input', '', 'mt-1');
          input.type = question.kind === 'single' ? 'radio' : 'checkbox';
          input.name = 'question-' + index;
          input.value = String(optionIndex);
          label.append(input, element('span', option));
          block.append(label);
        });
        dialogQuestions.append(block);
      });
      submit.hidden = !quiz.can_submit;
    } catch {
      if (request === openRequest) dialogStatus.textContent = 'Nepavyko įkelti testo.';
    }
  }

  dialogForm.addEventListener('submit', async event => {
    event.preventDefault();
    if (!taskId || answering || submit.hidden) return;
    const answers = [...dialogQuestions.children].map(block => [...block.querySelectorAll('input:checked')].map(input => Number(input.value)));
    const unanswered = answers.findIndex(answer => !answer.length);
    if (unanswered >= 0) {
      dialogStatus.textContent = 'Atsakykite į visus klausimus.';
      dialogQuestions.children[unanswered].querySelector('input').focus();
      return;
    }
    answering = submit.disabled = close.disabled = true;
    dialogStatus.textContent = 'Išsaugomas rezultatas…';
    try {
      const result = await rpc('task_quiz_submit', { p_task_id: taskId, p_answers: answers });
      showResult(result);
      try {
        await onCompleted();
      } catch {
        dialogStatus.textContent += ' Užduočių sąrašas bus atnaujintas perkrovus puslapį.';
      }
    } catch {
      dialogStatus.textContent = 'Nepavyko patvirtinti rezultato. Galite pateikti atsakymus dar kartą.';
    } finally {
      answering = submit.disabled = close.disabled = false;
    }
  });

  if (!canCreate) return { open };
  const builder = document.getElementById('taskQuizBuilder');
  const register = document.getElementById('taskQuizRegister');
  const choice = document.getElementById('taskQuizChoice');
  const select = document.getElementById('taskQuizSelect');
  const builderForm = builder.querySelector('form');
  const questions = builder.querySelector('[data-quiz-questions]');
  const add = builder.querySelector('[data-quiz-add]');
  const edit = builder.querySelector('[data-quiz-edit]');
  const copy = builder.querySelector('[data-quiz-copy]');
  const removeQuiz = builder.querySelector('[data-quiz-delete]');
  const cancelEdit = builder.querySelector('[data-quiz-cancel-edit]');
  const quizSource = builderForm.elements.quizSource;
  const quizTitle = builderForm.elements.quizTitle;
  const save = builder.querySelector('button[type="submit"]');
  const status = builder.querySelector('[data-quiz-status]');
  const editors = [];
  let sequence = 0, draft, editId;

  function updateSourceActions() {
    copy.disabled = edit.disabled = removeQuiz.disabled = !quizSource.value;
  }

  async function loadQuizzes() {
    try {
      const rows = await rpc('task_quiz_list', { p_mode: mode });
      const value = select.value;
      const sourceValue = quizSource.value;
      select.replaceChildren(new Option('Be vidinio testo', ''), ...rows.map(quiz =>
        new Option(quiz.title + ' (' + quiz.question_count + ')', quiz.id)));
      quizSource.replaceChildren(new Option('Pasirinkite testą', ''), ...rows.map(quiz => new Option(quiz.title, quiz.id)));
      if (rows.some(quiz => quiz.id === sourceValue)) quizSource.value = sourceValue;
      updateSourceActions();
      if (rows.some(quiz => quiz.id === value)) select.value = value;
      choice.classList.remove('hidden');
    } catch {
      choice.classList.add('hidden');
    }
  }

  function resetDraft() {
    if (draft?.photos?.length) void removeReportPhotos(bucket, draft.photos);
    draft = undefined;
  }
  builderForm.addEventListener('input', resetDraft);
  builderForm.addEventListener('change', resetDraft);
  quizSource.addEventListener('change', updateSourceActions);
  function updateEditors() {
    add.disabled = editors.length >= 30;
    editors.forEach((editor, index) => {
      editor.setNumber(index + 1);
      editor.remove.disabled = editors.length <= 1;
    });
  }
  function appendQuestion(source) {
    if (editors.length >= 30) return;
    resetDraft();
    const editor = questionEditor(++sequence, item => {
      if (editors.length <= 1) return;
      editors.splice(editors.indexOf(item), 1);
      item.node.remove();
      resetDraft();
      updateEditors();
    }, source);
    editors.push(editor);
    questions.append(editor.node);
    updateEditors();
  }
  add.addEventListener('click', () => appendQuestion());
  appendQuestion();
  function populateBuilder(title, sourceQuestions, quizId) {
    resetDraft();
    editId = quizId;
    quizTitle.value = title;
    save.textContent = editId ? 'Išsaugoti pakeitimus' : 'Išsaugoti testą';
    cancelEdit.hidden = !editId;
    editors.length = 0;
    questions.replaceChildren();
    sourceQuestions.forEach(appendQuestion);
  }
  async function loadSource(asCopy) {
    const id = quizSource.value;
    if (!id) return;
    builderForm.inert = true;
    status.textContent = 'Kraunamas testas…';
    try {
      const source = await rpc('task_quiz_copy_source', { p_quiz_id: id, p_mode: mode });
      if (!source?.questions.length) throw new Error('quiz unavailable');
      populateBuilder(asCopy ? source.title.slice(0, 141) + ' (kopija)' : source.title,
        source.questions, asCopy ? undefined : id);
      status.textContent = asCopy ? 'Kopija bus išsaugota kaip naujas testas.'
        : 'Pakeitimai bus taikomi naujoms užduotims. Priskirtose užduotyse liks ankstesnė testo versija.';
    } catch {
      status.textContent = 'Nepavyko įkelti testo.';
    } finally {
      builderForm.inert = false;
      quizTitle.focus();
    }
  }
  edit.addEventListener('click', () => loadSource(false));
  copy.addEventListener('click', () => loadSource(true));
  cancelEdit.addEventListener('click', () => {
    populateBuilder('', [undefined]);
    status.textContent = '';
    quizSource.focus();
  });
  removeQuiz.addEventListener('click', async () => {
    const id = quizSource.value;
    if (!id) return;
    const title = quizSource.selectedOptions[0].textContent;
    builderForm.inert = true;
    try {
      if (!await confirmModal({
        title: 'Ištrinti testą?',
        message: `Testas „${title}“ bus pašalintas iš naujoms užduotims skirtų testų sąrašo. Esamos užduotys ir rezultatai bus išsaugoti.`,
        confirmText: 'Ištrinti testą',
        type: 'danger'
      })) return;
      if (!await rpc('task_delete_quiz', { p_quiz_id: id, p_mode: mode })) throw new Error('quiz unavailable');
      if (editId === id) populateBuilder('', [undefined]);
      if (select.value === id) {
        select.value = '';
        select.dispatchEvent(new Event('change'));
      }
      quizSource.selectedOptions[0].remove();
      quizSource.value = '';
      updateSourceActions();
      await loadQuizzes();
      status.textContent = 'Testas pašalintas iš sąrašo.';
    } catch (error) {
      status.textContent = error?.message === 'quiz_used_by_instruction'
        ? 'Testas prisegtas prie instrukcijos. Prieš ištrindami atsiekite jį instrukcijos nustatymuose.'
        : 'Nepavyko ištrinti testo.';
    } finally {
      builderForm.inert = false;
      quizSource.focus();
    }
  });
  builderForm.addEventListener('submit', async event => {
    event.preventDefault();
    const title = quizTitle.value.trim();
    const data = editors.map(editor => editor.data());
    if (!title || data.some(question => !question.text || question.options.some(option => !option)
      || (question.kind === 'single' ? question.correct.length !== 1 : question.correct.length < 2)
      || (question.file && !imageType.test(question.file.type)))) {
      status.textContent = 'Patikrinkite klausimus, pažymėtus teisingus atsakymus ir paveikslėlius.';
      return;
    }
    const controls = [...builderForm.elements];
    const states = controls.map(control => control.disabled);
    controls.forEach(control => { control.disabled = true; });
    status.textContent = 'Išsaugomas testas…';
    try {
      draft ??= { id: crypto.randomUUID() };
      if (!draft.photos) {
        const photos = [];
        for (const [index, question] of data.entries()) {
          let file = question.file;
          if (!file && question.sourceImage) {
            const { data: image, error } = await bucket.download(question.sourceImage);
            if (error || !image) throw error ?? new Error('quiz image unavailable');
            file = new File([image], 'quiz-image', { type: image.type });
          }
          if (file) photos.push({ file, category: String(index) });
        }
        draft.photos = await uploadReportPhotos(bucket, photos, (_file, index) =>
          user.id + '/' + draft.id + '/' + index + '-' + crypto.randomUUID());
      }
      const paths = new Map(draft.photos.map(photo => [Number(photo.category), photo.file_path]));
      const args = {
        p_id: draft.id, p_title: title, p_mode: mode,
        p_questions: data.map(({ file, sourceImage, ...question }, index) => ({ ...question, image: paths.get(index) ?? null }))
      };
      const id = editId
        ? await rpc('task_replace_quiz', { ...args, p_quiz_id: editId })
        : await rpc('task_create_quiz', args);
      draft = undefined;
      builderForm.reset();
      populateBuilder('', [undefined]);
      await loadQuizzes();
      if ([...quizSource.options].some(option => option.value === id)) quizSource.value = id;
      if ([...select.options].some(option => option.value === id)) {
        select.value = id;
        select.dispatchEvent(new Event('change'));
      }
      status.textContent = 'Testas išsaugotas.';
    } catch (error) {
      status.textContent = error?.message === 'quiz_unavailable'
        ? 'Testas jau pakeistas arba ištrintas. Atnaujinkite testų sąrašą.'
        : 'Nepavyko išsaugoti testo. Bandykite dar kartą.';
      if (error?.message === 'quiz_unavailable') await loadQuizzes();
    } finally {
      controls.forEach((control, index) => { control.disabled = states[index]; });
      updateSourceActions();
      save.disabled = false;
      updateEditors();
    }
  });

  const previous = register.querySelector('[data-quiz-prev]'), next = register.querySelector('[data-quiz-next]');
  const registerStatus = register.querySelector('[data-quiz-status]');
  const results = register.querySelector('[data-quiz-results]');
  let page = 0, registerRequest = 0;
  async function loadRegister() {
    const request = ++registerRequest;
    previous.disabled = next.disabled = true;
    registerStatus.textContent = 'Įkeliamas registras…';
    try {
      const { data, error } = await supabase.rpc('task_quiz_register', { p_mode: mode }).range(page * 25, page * 25 + 25);
      if (request !== registerRequest) return;
      if (error) throw error;
      results.replaceChildren(...data.slice(0, 25).map(result => {
        const row = element('tr', '', 'border-t border-slate-700');
        row.append(...[result.driver_name, result.quiz_title, date.format(new Date(result.submitted_at)), score(result)]
          .map(value => element('td', value, 'p-2')));
        return row;
      }));
      registerStatus.textContent = data.length ? '' : 'Testų rezultatų nėra.';
      previous.disabled = page === 0;
      next.disabled = data.length <= 25;
    } catch {
      if (request === registerRequest) registerStatus.textContent = 'Nepavyko įkelti rezultatų.';
      previous.disabled = page === 0;
    }
  }
  register.addEventListener('toggle', () => { if (register.open) void loadRegister(); });
  previous.addEventListener('click', () => { page--; void loadRegister(); });
  next.addEventListener('click', () => { page++; void loadRegister(); });
  builder.classList.remove('hidden');
  register.classList.remove('hidden');
  void loadQuizzes();
  return { open };
}
