// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// The host guide shows only what fits the answers the start pages put in the address.
(function () {
  const asked = new URLSearchParams(location.search);
  const kept = document.documentElement.dataset;
  if (["discord", "slack"].includes(asked.get("from"))) kept.from = asked.get("from");
  if (["rented", "home", "try"].includes(asked.get("on"))) kept.on = asked.get("on");
})();
