// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// Puts the visitor's own system first. An iPad calls itself a Mac, so only its touch screen tells them apart.
(function () {
  var ua = navigator.userAgent;
  var os = /iPhone|iPad|iPod/.test(ua) ? "ios"
    : /Android/.test(ua) ? "android"
    : /Windows NT/.test(ua) ? "windows"
    : /Macintosh/.test(ua) ? (navigator.maxTouchPoints > 1 ? "ios" : "macos")
    : /Linux/.test(ua) ? "linux" : "";
  if (os) document.documentElement.setAttribute("data-os", os);
})();
