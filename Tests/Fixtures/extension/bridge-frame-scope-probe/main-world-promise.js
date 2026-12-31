/*! A file of several statements that ends in a promise: it runs, and answers nothing. Run again in the same document,
    its const throws before any of it runs, which answers nothing too: it counts its runs. */
window.dewMainWorldRuns = (window.dewMainWorldRuns || 0) + 1;
window.dewMainWorldEnded = 'ran';
const dewMainWorldConst = 1;
Promise.resolve('never read');
