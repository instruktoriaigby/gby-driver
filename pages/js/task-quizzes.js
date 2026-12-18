import { isReportPhoto, removeReportPhotos, uploadReportPhotos } from './report-photos.js';
import { renderTaskQuizPrint } from './task-quiz-print.js';

const fieldClass = 'block w-full p-2 rounded-lg bg-slate-800 border border-slate-600';
const buttonClass = 'rounded-lg bg-slate-700 px-3 py-2';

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

function questionEditor(sequence, removeQuestion, source, imageUrl) {
  const node = element('fieldset', '', 'quiz-question space-y-3');
  const legend = element('legend', '', 'quiz-question-legend');
  const text = element('textarea', '', fieldClass + ' quiz-question-text');
  text.required = true;
  text.maxLength = 600;
  text.rows = 2;
  const image = element('input', '', fieldClass);
  image.type = 'file';
  image.accept = 'image/*,.heic,.heif,.avif';
  let sourceImage = source?.image ?? null;
  const savedImage = element('div', '', 'space-y-2');
  if (imageUrl) {
    const thumbnail = element('img', '', 'max-h-40 max-w-full rounded-lg object-contain');
    thumbnail.src = imageUrl;
    thumbnail.alt = 'Esamas klausimo paveikslėlis';
    savedImage.append(thumbnail);
  }
  const keepImage = element('p', 'Esamas paveikslėlis bus išsaugotas.', 'text-sm text-slate-300');
  savedImage.append(keepImage);
  const removeSourceImage = button('Pašalinti esamą paveikslėlį', () => {
    sourceImage = null;
    savedImage.hidden = true;
    node.dispatchEvent(new Event('input', { bubbles: true }));
  });
  savedImage.append(removeSourceImage);
  savedImage.hidden = !sourceImage;
  image.addEventListener('change', () => {
    keepImage.textContent = image.files?.length ? 'Pasirinktas failas pakeis esamą paveikslėlį.'
      : 'Esamas paveikslėlis bus išsaugotas.';
  });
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
    savedImage, element('p', 'Pažymėkite teisingus atsakymus.', 'text-sm text-slate-300'), answers, actions);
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

export function initTaskQuizzes({ supabase, user, mode, canCreate, canTransfer, confirmModal, tx, onCompleted, mount }) {
  const dialog = mount ? element('dialog', '', 'm-auto w-[calc(100%-2rem)] max-w-2xl max-h-[90vh] overflow-y-auto rounded-xl border border-slate-700 bg-slate-900 p-5 text-white backdrop:bg-black/70')
    : document.getElementById('taskQuizDialog');
  if (mount) {
    dialog.setAttribute('aria-labelledby', 'instructionQuizTitle');
    dialog.innerHTML = `
      <div class="flex items-start justify-between gap-4">
        <h2 id="instructionQuizTitle" class="text-xl font-semibold"></h2>
        <button type="button" class="${buttonClass}" data-quiz-close></button>
      </div>
      <form class="mt-4 space-y-4">
        <div data-quiz-questions class="space-y-4"></div>
        <button type="submit" class="rounded-lg bg-purple-600 px-3 py-2" hidden></button>
        <p data-quiz-status role="status" aria-live="polite"></p>
      </form>`;
    mount.after(dialog);
  }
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
  const score = row => row.score ?? (row.correct_count + '/' + row.question_count);
  let context, openRequest = 0, answering = false;
  if (mount) {
    close.textContent = tx('instruction_quiz.close', 'Uždaryti');
    submit.textContent = tx('instruction_quiz.submit', 'Pateikti testą');
  }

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

  async function loadImages(questions) {
    const paths = [...new Set(questions.map(question => question.image).filter(Boolean))];
    if (!paths.length) return new Map();
    const { data, error } = await bucket.createSignedUrls(paths, 3600);
    if (error || !data) throw error || new Error('image unavailable');
    return new Map(data.filter(image => image.signedUrl).map(image => [image.path, image.signedUrl]));
  }

  function questionImage(url) {
    const image = element('img', '', 'max-h-80 max-w-full rounded-lg object-contain');
    image.src = url;
    image.alt = tx('tasks.quiz_question_image', 'Klausimo paveikslėlis');
    return image;
  }

  function reviewTable(quiz, images) {
    const wrapper = element('div', '', 'overflow-x-auto');
    const table = element('table', '', 'w-full table-fixed text-left text-sm');
    const head = element('thead', '', 'bg-slate-800');
    const headings = element('tr');
    for (const [label, width] of [
      [tx('tasks.quiz_question', 'Klausimas'), 'w-2/5'],
      [tx('tasks.quiz_answers', 'Atsakymai'), 'w-3/5']
    ]) {
      const heading = element('th', label, 'px-3 py-2 ' + width);
      heading.scope = 'col';
      headings.append(heading);
    }
    head.append(headings);
    const body = element('tbody');
    quiz.questions.forEach((question, index) => {
      const row = element('tr', '', 'border-b border-slate-700 align-top');
      const prompt = element('th', (index + 1) + '. ' + question.text, 'break-words px-3 py-3 font-semibold');
      prompt.scope = 'row';
      if (images.has(question.image)) prompt.append(questionImage(images.get(question.image)));
      const answers = element('td', '', 'break-words px-3 py-3');
      const list = element('ul', '', 'space-y-2');
      const selected = quiz.result?.answers?.[index] ?? [];
      const correct = question.correct;
      question.options.forEach((option, number) => {
        const valid = correct?.includes(number);
        const label = valid == null ? '' : valid
          ? tx('tasks.quiz_correct', 'Teisingas') : tx('tasks.quiz_incorrect', 'Klaidingas');
        const text = element('li', '', valid === false ? 'text-red-300' : 'text-white');
        text.append(document.createTextNode(option));
        const details = [label, selected.includes(number) ? tx('tasks.quiz_selected', 'Pasirinktas') : ''].filter(Boolean);
        if (details.length) text.append(element('span', ' · ' + details.join(' · '), 'text-xs'));
        list.append(text);
      });
      answers.append(list);
      row.append(prompt, answers);
      body.append(row);
    });
    table.append(head, body);
    wrapper.append(table);
    dialogQuestions.replaceChildren(wrapper);
  }

  async function showReview(quiz, request) {
    if (quiz.result) {
      showResult(quiz.result);
      if (!Array.isArray(quiz.result.answers)) {
        dialogStatus.textContent += ' · ' + tx('tasks.quiz_answers_unrecorded', 'Pasirinkti atsakymai šiame rezultate neišsaugoti.');
      }
    } else {
      dialogStatus.textContent = '';
    }
    if (!quiz.questions?.length) return;
    const images = await loadImages(quiz.questions).catch(() => new Map());
    if (request === openRequest && dialog.open) reviewTable(quiz, images);
  }

  close.addEventListener('click', () => dialog.close());
  dialog.addEventListener('close', () => { openRequest++; context = undefined; });
  dialog.addEventListener('cancel', event => { if (answering) event.preventDefault(); });

  async function displayQuiz(selection) {
    if (answering) return;
    const request = ++openRequest;
    context = selection;
    dialogTitle.textContent = tx('instruction_quiz.test', 'Testas');
    dialogQuestions.replaceChildren();
    submit.hidden = true;
    dialogStatus.textContent = tx('instruction_quiz.loading', 'Įkeliamas testas…');
    if (!dialog.open) dialog.showModal();
    try {
      const quiz = selection.instructionId
        ? await rpc('instruction_quiz_open', { p_instruction_id: selection.instructionId })
        : await rpc('task_quiz_open', { p_task_id: selection.taskId });
      if (!quiz) throw new Error('quiz unavailable');
      if (request !== openRequest || !dialog.open) return;
      dialogTitle.textContent = quiz.title;
      selection.quizId = quiz.id;
      if (!quiz.can_submit || quiz.result) {
        await showReview(quiz, request);
        return;
      }
      const images = await loadImages(quiz.questions);
      if (quiz.questions.some(question => question.image && !images.has(question.image))) throw new Error('image unavailable');
      if (request !== openRequest || !dialog.open) return;
      dialogStatus.textContent = '';
      quiz.questions.forEach((question, index) => {
        const block = element('fieldset', '', 'space-y-2 rounded-lg border border-slate-600 p-3');
        block.disabled = !quiz.can_submit;
        block.append(element('legend', (index + 1) + '. ' + question.text, 'font-semibold'));
        if (question.image) {
          block.append(questionImage(images.get(question.image)));
        }
        block.append(element('p', question.kind === 'single'
          ? tx('instruction_quiz.single', 'Pasirinkite vieną atsakymą.')
          : tx('instruction_quiz.multiple', 'Pasirinkite visus teisingus atsakymus.'),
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
      if (request === openRequest) dialogStatus.textContent = tx('instruction_quiz.load_error', 'Nepavyko įkelti testo.');
    }
  }

  const open = taskId => displayQuiz({ taskId });
  const openInstruction = instructionId => displayQuiz({ instructionId, attemptId: crypto.randomUUID() });

  dialogForm.addEventListener('submit', async event => {
    event.preventDefault();
    if (!context || answering || submit.hidden) return;
    const answers = [...dialogQuestions.children].map(block => [...block.querySelectorAll('input:checked')].map(input => Number(input.value)));
    const unanswered = answers.findIndex(answer => !answer.length);
    if (unanswered >= 0) {
      dialogStatus.textContent = tx('instruction_quiz.answer_all', 'Atsakykite į visus klausimus.');
      dialogQuestions.children[unanswered].querySelector('input').focus();
      return;
    }
    answering = submit.disabled = close.disabled = true;
    dialogStatus.textContent = tx('instruction_quiz.saving', 'Išsaugomas rezultatas…');
    try {
      const result = context.instructionId
        ? await rpc('instruction_quiz_submit', {
          p_instruction_id: context.instructionId, p_quiz_id: context.quizId, p_attempt_id: context.attemptId, p_answers: answers
        })
        : await rpc('task_quiz_submit', { p_task_id: context.taskId, p_answers: answers });
      showResult(result);
      if (context.instructionId) return;
      const request = openRequest;
      const reviewed = await rpc('task_quiz_open', { p_task_id: context.taskId }).catch(() => null);
      if (reviewed && request === openRequest && dialog.open) await showReview(reviewed, request);
      try {
        await onCompleted();
      } catch {
        dialogStatus.textContent += ' Užduočių sąrašas bus atnaujintas perkrovus puslapį.';
      }
    } catch {
      dialogStatus.textContent = tx('instruction_quiz.submit_error', 'Nepavyko išsaugoti rezultato. Galite pateikti atsakymus dar kartą.');
    } finally {
      answering = submit.disabled = close.disabled = false;
    }
  });

  if (!canCreate) return { open, openInstruction };
  const builder = document.getElementById('taskQuizBuilder');
  const register = document.getElementById('taskQuizRegister');
  const choice = document.getElementById('taskQuizChoice');
  const select = document.getElementById('taskQuizSelect');
  const builderForm = builder.querySelector('form');
  const questions = builder.querySelector('[data-quiz-questions]');
  const add = builder.querySelector('[data-quiz-add]');
  const edit = builder.querySelector('[data-quiz-edit]');
  const copy = builder.querySelector('[data-quiz-copy]');
  const print = builder.querySelector('[data-quiz-print]');
  const removeQuiz = builder.querySelector('[data-quiz-delete]');
  const transferActions = builder.querySelector('[data-quiz-transfer-actions]');
  const transferCopy = builder.querySelector('[data-quiz-transfer-copy]');
  const transferMove = builder.querySelector('[data-quiz-transfer-move]');
  transferActions.hidden = !canTransfer;
  const cancelEdit = builder.querySelector('[data-quiz-cancel-edit]');
  const quizSource = builderForm.elements.quizSource;
  const quizTitle = builderForm.elements.quizTitle;
  const save = builder.querySelector('button[type="submit"]');
  const status = builder.querySelector('[data-quiz-status]');
  const editors = [];
  let sequence = 0, draft, editId, transferDraft;

  function updateSourceActions() {
    for (const control of [copy, edit, print, removeQuiz, transferCopy, transferMove]) {
      control.disabled = !quizSource.value;
    }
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
  function appendQuestion(source, imageUrl) {
    if (editors.length >= 30) return;
    resetDraft();
    const editor = questionEditor(++sequence, item => {
      if (editors.length <= 1) return;
      editors.splice(editors.indexOf(item), 1);
      item.node.remove();
      resetDraft();
      updateEditors();
    }, source, imageUrl);
    editors.push(editor);
    questions.append(editor.node);
    updateEditors();
  }
  add.addEventListener('click', () => appendQuestion());
  appendQuestion();
  function populateBuilder(title, sourceQuestions, quizId, images = new Map()) {
    resetDraft();
    editId = quizId;
    quizTitle.value = title;
    save.textContent = editId ? 'Išsaugoti pakeitimus' : 'Išsaugoti testą';
    cancelEdit.hidden = !editId;
    editors.length = 0;
    questions.replaceChildren();
    sourceQuestions.forEach(question => appendQuestion(question, images.get(question?.image)));
  }
  async function loadSource(asCopy) {
    const id = quizSource.value;
    if (!id) return;
    builderForm.inert = true;
    status.textContent = 'Kraunamas testas…';
    try {
      const source = await rpc('task_quiz_copy_source', { p_quiz_id: id, p_mode: mode });
      if (!source?.questions.length) throw new Error('quiz unavailable');
      const images = await loadImages(source.questions).catch(() => new Map());
      populateBuilder(asCopy ? source.title.slice(0, 141) + ' (kopija)' : source.title,
        source.questions, asCopy ? undefined : id, images);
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
  print.addEventListener('click', async () => {
    const id = quizSource.value;
    if (!id) return;
    const preview = window.open('', '_blank');
    if (!preview) {
      status.textContent = 'Naršyklė užblokavo PDF peržiūros langą.';
      return;
    }
    preview.document.body.textContent = 'Ruošiama testo peržiūra…';
    try {
      const quiz = await rpc('task_quiz_copy_source', { p_quiz_id: id, p_mode: mode });
      if (!quiz?.questions.length) throw new Error('quiz unavailable');
      const images = await loadImages(quiz.questions);
      if (quiz.questions.some(question => question.image && !images.has(question.image))) {
        throw new Error('quiz image unavailable');
      }
      if (!preview.closed) renderTaskQuizPrint(preview, quiz, images);
    } catch {
      if (!preview.closed) preview.document.body.textContent = 'Nepavyko paruošti testo su visais paveikslėliais.';
    }
  });
  async function transferQuiz(move) {
    const id = quizSource.value;
    if (!canTransfer || !id) return;
    const target = mode === 'truck' ? 'car_transporter' : 'truck';
    const park = target === 'truck' ? 'Vilkikų parkas' : 'Autovežių parkas';
    const title = quizSource.selectedOptions[0].textContent;
    builderForm.inert = true;
    try {
      if (move && !await confirmModal({
        title: 'Perkelti testą?',
        message: `„${title}“ bus perkeltas į kitą parką. Paskirties parkas – ${park}. Jau priskirtos užduotys liks dabartiniame parke.`,
        confirmText: 'Perkelti testą'
      })) return;
      if (transferDraft?.id !== id || transferDraft.move !== move) transferDraft = { id, move, destination: crypto.randomUUID() };
      await rpc('task_transfer_quiz', { p_quiz_id: id, p_id: transferDraft.destination,
        p_source_mode: mode, p_target_mode: target, p_move: move });
      transferDraft = undefined;
      if (move && editId === id) populateBuilder('', [undefined]);
      await loadQuizzes();
      status.textContent = (move ? 'Testas perkeltas. ' : 'Testas nukopijuotas. ') + 'Paskirties parkas – ' + park + '.';
    } catch (error) {
      status.textContent = error?.message === 'quiz_used_by_instruction'
        ? 'Testas prisegtas prie instrukcijos. Galite jį nukopijuoti arba prieš perkeldami atsieti.'
        : 'Nepavyko ' + (move ? 'perkelti' : 'nukopijuoti') + ' testo.';
    } finally {
      builderForm.inert = false;
    }
  }
  transferCopy.addEventListener('click', () => transferQuiz(false));
  transferMove.addEventListener('click', () => transferQuiz(true));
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
      || (question.file && !isReportPhoto(question.file)))) {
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
          if (question.file) photos.push({ file: question.file, category: String(index) });
        }
        try {
          draft.photos = await uploadReportPhotos(bucket, photos, (_file, index) =>
            user.id + '/' + draft.id + '/' + index + '-' + crypto.randomUUID());
        } catch (error) {
          status.textContent = error.message || 'Nepavyko įkelti testo paveikslėlio.';
          return;
        }
      }
      const paths = new Map(draft.photos.map(photo => [Number(photo.category), photo.file_path]));
      const args = {
        p_id: draft.id, p_title: title, p_mode: mode,
        p_questions: data.map(({ file, sourceImage, ...question }, index) => ({
          ...question, image: paths.get(index) ?? sourceImage
        }))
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
      const errors = {
        quiz_unavailable: 'Testas jau pakeistas arba ištrintas. Atnaujinkite testų sąrašą.',
        quiz_forbidden: 'Ši paskyra neturi teisių išsaugoti šio parko testo.',
        quiz_invalid: 'Patikrinkite testo pavadinimą, klausimus ir teisingus atsakymus.',
        quiz_image_invalid: 'Paveikslėlio nepavyko susieti su testu. Išsaugokite testą dar kartą.'
      };
      status.textContent = error?.code === 'PGRST202'
        ? 'Trūksta testo išsaugojimo funkcijos „Supabase“. Reikia įdiegti migraciją.'
        : errors[error?.message] || 'Nepavyko išsaugoti testo. Bandykite dar kartą.';
      if (error?.message === 'quiz_image_invalid') resetDraft();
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
      const { data, error } = await supabase.rpc('instruction_quiz_result_list', { p_mode: mode }).range(page * 25, page * 25 + 25);
      if (request !== registerRequest) return;
      if (error) throw error;
      results.replaceChildren(...data.slice(0, 25).map(result => {
        const row = element('tr', '', 'border-t border-slate-700');
        row.append(...[result.driver_name, result.quiz_title, date.format(new Date(result.submitted_at)), result.score || '—',
          tx('instruction_quiz.source_' + result.source, result.source)]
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
  return { open, openInstruction, refreshRegister: () => register.open && loadRegister() };
}
