// Google's sign-in, then its own when that fails.
document.getElementById('google').addEventListener('click', () => {
  chrome.runtime.sendMessage('prompt', (error) => { document.getElementById('email').hidden = !error })
})
