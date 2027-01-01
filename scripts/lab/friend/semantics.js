// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
every => {
  const found = [];
  const visit = root => {
    for (const node of root.querySelectorAll('flt-semantics, input, textarea, a, button, h1')) {
      const box = node.getBoundingClientRect();
      if (box.width < 1 || box.height < 1 || box.right <= 0 || box.bottom <= 0 || box.left >= innerWidth || box.top >= innerHeight) continue;
      if (getComputedStyle(node).visibility === 'hidden') continue;  // Nobody can tap what is not shown.
      const slider = node.type === 'range', field = !slider && node.matches('input, textarea');
      const own = [...node.childNodes].filter(n => n.nodeType === 3 || (n.nodeType === 1 && n.tagName === 'SPAN')).map(n => n.textContent).join(' ');
      const name = node.getAttribute('aria-label') || own;
      const role = slider ? 'slider' : field ? 'field' : (node.getAttribute('role') || ({A: 'link', BUTTON: 'button', H1: 'heading'})[node.tagName] || (name ? 'text' : ''));
      if (!every && !name && !field && !role) continue;
      const item = {role, name: name || '', value: (field || slider) && node.type !== 'password' ? node.value : '', x: box.x, y: box.y, w: box.width, h: box.height,
        enabled: node.getAttribute('aria-disabled') !== 'true' && !node.disabled, focused: node === document.activeElement,
        checked: node.getAttribute('aria-checked') || node.getAttribute('aria-selected') || ''};
      if (every) {
        item.depth = 0;
        for (let up = node.parentElement; up; up = up.parentElement) item.depth++;
        item.raw = {tag: node.tagName.toLowerCase(), ...Object.fromEntries([...node.attributes].map(a => [a.name, a.value]))};
      }
      found.push(item);
    }
  };
  visit(document);
  for (const host of document.querySelectorAll('*')) if (host.shadowRoot) visit(host.shadowRoot);
  return found;
}
