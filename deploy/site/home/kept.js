// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// The host guide shows only what fits the answers the start pages put in the address.
(function () {
  const asked = new URLSearchParams(location.search);
  const kept = document.documentElement.dataset;
  if (asked.get("from") === "discord") kept.from = "discord";
  if (["rented", "home", "try"].includes(asked.get("on"))) kept.on = asked.get("on");
})();
