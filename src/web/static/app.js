// Conveniences only: every page works without this file.
'use strict';

document.addEventListener('submit', (event) => {
  const message = (event.submitter && event.submitter.dataset.confirm) || event.target.dataset.confirm;
  if (message && !window.confirm(message)) event.preventDefault();
});

document.addEventListener('click', async (event) => {
  const button = event.target.closest('[data-copy]');
  if (!button) return;
  const text = new URL(button.dataset.copy, location.href).href;
  await navigator.clipboard.writeText(button.dataset.raw ? button.dataset.copy : text);
  button.textContent = '✓ ' + button.textContent.replace(/^✓ /, '');
});

const drop = document.querySelector('.drop');
if (drop) {
  const input = drop.querySelector('input[type=file]');
  const take = (files) => {
    if (files.length) input.files = files;
  };
  drop.addEventListener('dragover', (event) => {
    event.preventDefault();
    drop.classList.add('over');
  });
  drop.addEventListener('dragleave', () => drop.classList.remove('over'));
  drop.addEventListener('drop', (event) => {
    event.preventDefault();
    drop.classList.remove('over');
    take(event.dataTransfer.files);
  });
  document.addEventListener('paste', (event) => take(event.clipboardData.files));
}
