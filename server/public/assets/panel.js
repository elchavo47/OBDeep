// Confirmation for dangerous forms (data-confirm). No inline script anywhere: the CSP forbids it.
document.addEventListener('submit', (event) => {
  const message = event.target.getAttribute('data-confirm');
  if (message && !window.confirm(message)) event.preventDefault();
});
document.addEventListener('click', (event) => {
  const target = event.target.closest('[data-copy]');
  if (target) navigator.clipboard.writeText(target.getAttribute('data-copy'));
});
