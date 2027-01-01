// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// Shows "Nothing opened?" by who has the front, since no page is told whether a link found its app.
(function () {
  const PATIENCE = 2000;
  // Nobody reads a question for longer, so whoever stays away over a minute was in the app.
  const LONG_AWAY = 60000;
  // A phone does not tell a page about its own question, so there the words always stand.
  if (matchMedia("(pointer: coarse)").matches) return;

  const root = document.documentElement;
  let pressed = false;
  // Once the words were up nothing had opened in time, and a long absence no longer says otherwise.
  let shown = false;
  let leftAt = 0;
  let timer = 0;

  function say(what) {
    root.dataset.opens = what;
  }

  function wait() {
    clearTimeout(timer);
    timer = setTimeout(function () {
      if (!document.hasFocus()) return;
      shown = true;
      say("nothing");
    }, PATIENCE);
  }

  say("quiet");
  addEventListener("click", function (event) {
    if (!event.target.closest('a[href^="slimm:"]')) return;
    pressed = true;
    shown = false;
    say("quiet");
    wait();
  });
  // Another address was typed, and nothing of that one was pressed yet.
  addEventListener("submit", function () {
    pressed = false;
    clearTimeout(timer);
    say("quiet");
  });
  // Beside a question or an app that came up the words are wrong, but hidden they would lose the keyboard's place.
  addEventListener("blur", function () {
    leftAt = Date.now();
    if (!document.activeElement?.closest(".nothing")) say("quiet");
  });
  addEventListener("focus", function () {
    if (!shown && Date.now() - leftAt > LONG_AWAY) pressed = false;
    if (pressed) wait();
  });
})();
