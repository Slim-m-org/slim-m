// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/** Where the browser's focus went, for a field that takes no cursor. It keeps no keys, values or names of anything but fields. */
(() => {
  const ring = [], KEEP = 300;
  const what = el => {
    if (!el || !el.tagName) return el ? el.nodeName || 'window' : 'nothing';
    const box = el.getBoundingClientRect(), tag = el.tagName.toLowerCase();
    const facts = ['id', 'tabindex', 'role', 'data-semantics-role'].filter(a => el.hasAttribute(a)).map(a => `${a}=${el.getAttribute(a)}`);
    if (tag === 'input' || tag === 'textarea') facts.push(`label=${(el.getAttribute('aria-label') || '').split('\n')[0].slice(0, 40)}`);
    return `${tag} ${facts.join(' ')} ${Math.round(box.width)}x${Math.round(box.height)}@${Math.round(box.x)},${Math.round(box.y)}`;
  };
  const active = () => {
    let el = document.activeElement;
    while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
    return what(el);
  };
  const note = (kind, more) => {
    ring.push({t: Math.round(performance.now()), kind, ...more});
    if (ring.length > KEEP) ring.shift();
  };
  const mark = name => note(name, {active: active(), page_has_focus: document.hasFocus()});
  const on = (type, act) => window.addEventListener(type, act, true);
  const first = event => event.composedPath()[0];
  for (const type of ['focusin', 'focusout']) on(type, e => note(type, {target: what(first(e))}));
  for (const type of ['focus', 'blur']) on(type, e => e.target === window && note('window ' + type, {}));
  on('pointerdown', e => note('pointerdown', {target: what(first(e)), at: document.elementsFromPoint(e.clientX, e.clientY).slice(0, 6).map(what), active: active()}));
  on('pointerup', () => { for (const ms of [0, 300]) setTimeout(mark, ms, `after tap +${ms} ms`); });
  on('paste', () => { mark('before paste'); for (const ms of [0, 500]) setTimeout(mark, ms, `after paste +${ms} ms`); });
  for (const name of ['focus', 'blur']) {
    const real = HTMLElement.prototype[name];
    HTMLElement.prototype[name] = function (...given) {
      const stack = (new Error().stack || '').split('\n').slice(2, 7).map(line => line.trim().replace(/\w+:\/\/[^/\s)]+\//g, ''));
      note(`.${name}()`, {target: what(this), stack});
      return real.apply(this, given);
    };
  }
  window.labFocus = {mark, dump: () => ({now: active(), kept: ring.slice()})};
})();
