/*! A file for the page's world: a global the worker then calls, as password managers register their elements. */
(() => {
  'use strict';
  window.dewMainWorld = async (name) => {
    customElements.define(name, class extends HTMLElement {});
    delete window.dewMainWorld;
    return `${typeof customElements.get(name)} ${window.dewMainWorldEnded}`;
  };
})();
