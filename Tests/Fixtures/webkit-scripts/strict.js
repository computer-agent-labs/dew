// The page's own script (its policy lets in scripts from its own origin only): the button says it was pressed.
addEventListener('DOMContentLoaded', () => {
  const button = document.getElementById('button');
  button.addEventListener('click', () => { button.textContent = 'Pressed'; });
});
