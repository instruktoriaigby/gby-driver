export function renderTaskQuizPrint(preview, quiz, images) {
  const document = preview.document;
  document.title = quiz.title;
  document.documentElement.lang = 'lt';
  const style = document.createElement('style');
  style.textContent = `
    @page { size: A4; margin: 15mm; }
    body { font: 11pt/1.45 Arial, sans-serif; color: #172033; max-width: 180mm; margin: 1.5rem auto; }
    h1 { font-size: 19pt; margin-block: 0.75rem; }
    h2 { font-size: 11pt; margin: 0 0 0.35rem; }
    .identity { display: flex; justify-content: space-between; flex-wrap: wrap; gap: 1rem; margin-bottom: 1rem; }
    .question { break-inside: avoid; border: 1px solid #aeb8c8; border-radius: 0.35rem; margin: 0 0 0.7rem; padding: 0.7rem; }
    .question img { max-width: 100%; max-height: 65mm; object-fit: contain; display: block; margin: 0.4rem 0; }
    ul { list-style: none; padding: 0; margin: 0.3rem 0 0; }
    li { margin-block: 0.22rem; }
    .checkbox { display: inline-block; border: 1px solid currentColor; width: 0.75em; height: 0.75em; margin-right: 0.5rem; }
    @media print { button { display: none; } body { margin: 0; } }
    @media screen { body { padding-inline: 1rem; } }
  `;
  document.head.append(style);

  function node(tag, text = '', className = '') {
    const item = document.createElement(tag);
    item.textContent = text;
    item.className = className;
    return item;
  }
  const print = node('button', 'Spausdinti arba išsaugoti PDF');
  print.type = 'button';
  print.addEventListener('click', () => preview.print());
  const identity = node('div', '', 'identity');
  identity.append(node('span', 'Vardas ir pavardė __________________________'), node('span', 'Data ____________'));
  const questions = quiz.questions.map((question, index) => {
    const block = node('section', '', 'question');
    block.append(node('h2', (index + 1) + '. ' + question.text));
    if (images.has(question.image)) {
      const image = node('img');
      image.src = images.get(question.image);
      image.alt = 'Klausimo paveikslėlis';
      block.append(image);
    }
    block.append(node('div', question.kind === 'multiple' ? 'Pažymėkite visus teisingus atsakymus.' : 'Pažymėkite vieną atsakymą.'));
    const options = node('ul');
    question.options.forEach(option => {
      const item = node('li');
      const checkbox = node('span', '', 'checkbox');
      checkbox.setAttribute('aria-hidden', 'true');
      item.append(checkbox, document.createTextNode(option));
      options.append(item);
    });
    block.append(options);
    return block;
  });
  document.body.replaceChildren(print, node('h1', quiz.title), identity, ...questions);
}
