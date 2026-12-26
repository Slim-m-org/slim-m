// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// The list beside a guide: marks the section that is being read. Without it the list still works.
(function () {
  const rail = document.querySelector(".rail");
  const wide = matchMedia("(min-width: 64rem)");
  const marks = Array.from(rail.querySelectorAll('a[href^="#"]'), (link) => ({
    link,
    section: document.getElementById(link.hash.slice(1)),
  }));
  let waiting = false;

  function mark() {
    waiting = false;
    const there = marks.filter(({ section }) => section.getClientRects().length);
    const line = innerHeight / 3;
    const atEnd = innerHeight + scrollY >= document.documentElement.scrollHeight - 2;
    const read = atEnd && scrollY > 0 ? there.at(-1) : there.findLast(({ section }) => section.getBoundingClientRect().top < line);
    for (const { link } of marks) {
      if (link === read?.link) link.setAttribute("aria-current", "true");
      else link.removeAttribute("aria-current");
    }
  }

  function soon() {
    if (!waiting) requestAnimationFrame(mark);
    waiting = true;
  }

  // An address can name something in a closed row.
  function reveal() {
    const named = location.hash && document.getElementById(location.hash.slice(1));
    const row = named && named.closest("details:not(.rail)");
    if (!row || row.open) return;
    row.open = true;
    named.scrollIntoView();
  }

  function fit() {
    rail.open = wide.matches;
  }

  rail.addEventListener("click", function (event) {
    if (!wide.matches && event.target.closest("a")) rail.open = false;
  });
  wide.addEventListener("change", fit);
  addEventListener("scroll", soon, { passive: true });
  addEventListener("resize", soon);
  addEventListener("hashchange", reveal);
  fit();
  reveal();
  mark();
})();
