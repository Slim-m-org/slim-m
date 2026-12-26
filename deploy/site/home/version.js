// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// Puts the version the official server runs where a guide names one. If that fails, the written number stays.
(async function () {
  const places = document.querySelectorAll("[data-version]");
  const parts = (text) => (/^\d{1,4}\.\d{1,4}\.\d{1,4}$/.test(text) ? text.split(".").map(Number) : null);

  function newer(one, other) {
    const at = one.findIndex((part, n) => part !== other[n]);
    return at >= 0 && one[at] > other[at];
  }

  try {
    const answer = await fetch("/version", { credentials: "omit" });
    const { version } = answer.ok ? await answer.json() : {};
    const now = parts(version);
    if (!now) return;
    for (const place of places) {
      const written = parts(place.textContent);
      if (written && newer(now, written)) place.textContent = version;
    }
  } catch {}
})();
