// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// The host guide shows one path: the one from the start pages, else a rented server until a card is clicked. ?on=all shows everything.
(function () {
  const kept = document.documentElement.dataset;
  const paths = ["rented", "home", "try"];
  const asked = new URLSearchParams(location.search);
  if (["discord", "slack"].includes(asked.get("from"))) kept.from = asked.get("from");
  if (paths.includes(asked.get("on"))) kept.on = asked.get("on");
  if (asked.has("on")) return;

  function show() {
    kept.on = paths.find((path) => location.hash === `#${path}`) ?? kept.on ?? "rented";
    for (const card of document.querySelectorAll(".ways a")) {
      if (card.hash === `#${kept.on}`) card.setAttribute("aria-current", "true");
      else card.removeAttribute("aria-current");
    }
  }

  kept.cards = "";
  show();
  addEventListener("DOMContentLoaded", show);
  addEventListener("hashchange", show);
  // The cards stay where they are and only the steps below them change.
  addEventListener("click", function (event) {
    const card = event.target.closest?.(".ways a");
    if (!card || event.ctrlKey || event.metaKey || event.shiftKey) return;
    event.preventDefault();
    history.replaceState(null, "", card.hash);
    show();
  });
})();
