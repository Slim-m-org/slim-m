// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// Names the chosen system on the root, before the first paint. An address like #mac goes before everything else.
(function () {
  const root = document.documentElement;
  const { names, kept } = document.currentScript.dataset;
  const known = names.split(" ");
  const place = `slimm-choice-${kept}`;

  function own() {
    const ua = navigator.userAgent;
    // The order counts: an iPhone also says "Mac OS X", and an Android also says Linux.
    if (/iPhone|iPad|iPod/.test(ua)) return "iphone";
    if (/Android/.test(ua)) return "android";
    if (/Windows NT/.test(ua)) return "windows";
    // An iPad calls itself a Mac, so only its touch screen tells them apart.
    if (/Macintosh/.test(ua)) return navigator.maxTouchPoints > 1 ? "iphone" : "mac";
    // An Android that asks for the desktop page calls itself Linux, so a touch screen alone gets the whole list.
    if (/Linux/.test(ua) && !matchMedia("(hover: none) and (pointer: coarse)").matches) return "linux";
    return "";
  }

  // A browser may refuse the storage, and then the choice lasts as long as the page.
  function remembered() {
    try {
      const name = localStorage.getItem(place);
      return known.includes(name) ? name : "";
    } catch {
      return "";
    }
  }

  function remember(name) {
    try {
      localStorage.setItem(place, name);
    } catch {}
  }

  function mark() {
    for (const link of document.querySelectorAll(".choice a")) {
      if (link.hash === `#${root.dataset.show}`) link.setAttribute("aria-current", "true");
      else link.removeAttribute("aria-current");
    }
  }

  function show() {
    const asked = location.hash.slice(1);
    const chosen = known.includes(asked) ? asked : "";
    if (kept && chosen) remember(chosen);
    // In a guide an address like #calls leaves the choice as it is.
    const name = chosen || (kept ? root.dataset.show || remembered() || known[0] : own());
    if (name) root.dataset.show = name;
    else delete root.dataset.show;
    mark();
    return name;
  }

  show();
  addEventListener("DOMContentLoaded", mark);
  addEventListener("hashchange", function () {
    const name = show();
    if (!kept && name) document.getElementById(`${name}-title`).focus({ preventScroll: true });
  });

  // In a guide the page stays where it is and only the boxes change.
  if (kept) {
    addEventListener("click", function (event) {
      const link = event.target.closest?.(".choice a");
      if (!link || event.ctrlKey || event.metaKey || event.shiftKey) return;
      event.preventDefault();
      history.replaceState(null, "", link.hash);
      show();
    });
  }
})();
