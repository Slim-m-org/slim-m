// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// Puts the visitor's own system first, before the first paint.
(function () {
  const ua = navigator.userAgent;
  // The order counts: an iPhone also says "Mac OS X", and an Android also says Linux.
  const systems = [
    ["ios", /iPhone|iPad|iPod/],
    ["android", /Android/],
    ["windows", /Windows NT/],
    ["macos", /Macintosh/],
    ["linux", /Linux/],
  ];
  const found = systems.find(function (system) {
    return system[1].test(ua);
  });
  if (!found) return;
  // An iPad calls itself a Mac, so only its touch screen tells them apart.
  const iPad = found[0] === "macos" && navigator.maxTouchPoints > 1;
  document.documentElement.dataset.os = iPad ? "ios" : found[0];
})();
