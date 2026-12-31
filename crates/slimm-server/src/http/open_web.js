// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// Learns whether this server has the web client. Until then "Open in web" keeps its place unseen, so nothing moves under a finger.
(function () {
  const PATIENCE = 5000;
  const root = document.documentElement;
  const web = document.getElementById("web");
  // The site's "Open in web" ends in #web. A page that finishes something is never skipped that way.
  let goesOn = location.hash === "#web" && "skips" in web.dataset;

  // Only the first answer counts, and only a real one may take the button away.
  function settle(served) {
    if (root.dataset.web) return;
    root.dataset.web = served === false ? "no" : "yes";
    if (served && goesOn) location.replace(web.href);
  }

  async function ask() {
    const answer = await fetch("/app/version.json", { cache: "no-store" });
    if (!answer.ok) return false;
    const text = await answer.text();
    try {
      return typeof JSON.parse(text).build === "string";
    } catch {
      return false;
    }
  }

  if (goesOn) root.dataset.asked = "web";
  addEventListener("click", function () {
    goesOn = false;
  });
  setTimeout(function () {
    settle();
  }, PATIENCE);
  ask().then(settle, function () {
    settle();
  });
})();
