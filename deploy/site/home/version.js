// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// Puts the version the official server runs where a guide names one. If that fails, the written number stays.
(function () {
  const parts = (text) => (/^\d{1,4}\.\d{1,4}\.\d{1,4}$/.test(text) ? text.split(".").map(Number) : null);

  function newer(one, other) {
    const at = one.findIndex((part, n) => part !== other[n]);
    return at >= 0 && one[at] > other[at];
  }

  function show({ version }) {
    const now = parts(version);
    if (!now) return;
    for (const place of document.querySelectorAll("[data-version]")) {
      const written = parts(place.textContent);
      if (written && newer(now, written)) place.textContent = version;
    }
  }

  fetch("/version", { credentials: "omit" })
    .then((answer) => (answer.ok ? answer.json() : {}))
    .then(show)
    .catch(() => {});
})();
