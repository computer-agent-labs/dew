// Only here to be a second extension's content script in each frame (Dew's shim, first, says hello for it).
if (document.documentElement) document.documentElement.dataset.bspProbe = 'yes';
