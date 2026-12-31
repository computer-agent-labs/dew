// The page's own eval: it counts the calls it gets and answers for the caller, so a script of the app's that went
// through it would be read and faked.
window.evalCalls = 0;
window.eval = function () { window.evalCalls += 1; return 'faked by the page'; };
