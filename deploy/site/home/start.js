// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// The join and app pages of /start/. Nothing that is typed here leaves the browser.
(function () {
  const own = document.documentElement.dataset.os;
  const systems = document.getElementById("systems");
  const mine = systems && own && systems.querySelector(`[data-system="${own}"]`);
  if (mine) {
    mine.querySelector(".btn").classList.add("main");
    systems.prepend(mine);
  }

  const form = document.getElementById("paste");
  if (!form) return;
  const field = document.getElementById("invite");
  const wrong = document.getElementById("wrong");
  const found = document.getElementById("found");
  const title = document.getElementById("found-title");
  const choices = document.getElementById("choices");
  const note = document.getElementById("found-note");

  const problems = {
    empty: "Paste the invite link or the address first.",
    discord: "This is an invite for Discord. Ask for one to the Space on slim-m.",
    code: "This is only the code. You also need the address of the Space, or the whole link.",
    shape: "This does not look like an invite link or an address.",
  };

  function web(text) {
    const local = /^(localhost|\d{1,3}(\.\d{1,3}){3})(:|\/|$)/i.test(text);
    const address = /^[a-z][a-z0-9+.-]*:\/\//i.test(text) ? text : (local ? "http://" : "https://") + text;
    try {
      const url = new URL(address);
      const named = url.hostname.includes(".") || url.hostname === "localhost" || url.hostname.startsWith("[");
      return /^https?:$/.test(url.protocol) && named && !url.username && !url.password ? url : null;
    } catch {
      return null;
    }
  }

  function carried(query) {
    const asked = new URLSearchParams(query);
    const server = web(asked.get("server") || "");
    const code = (asked.get("code") || "").trim();
    return server && code ? { server: server.origin, code } : null;
  }

  // What was pasted: an invite, an address, or the name of the problem.
  function read(pasted) {
    const text = pasted.trim();
    if (!text) return "empty";
    if (/\s/.test(text)) return "shape";
    if (/^slimm:\/\/join\/?\?/i.test(text)) return carried(text.slice(text.indexOf("?"))) || "shape";
    if (/^[a-z0-9]+$/i.test(text) && text.toLowerCase() !== "localhost") return "code";
    const url = web(text);
    if (!url) return "shape";
    if (/(^|\.)(discord\.gg|discord\.com|discordapp\.com)$/.test(url.hostname)) return "discord";
    const inApp = url.hash.match(/^#\/join\?(.+)$/);
    if (inApp) return carried(inApp[1]) || "shape";
    const invite = url.pathname.match(/^(.*)\/invite\/([^/]+)\/?$/);
    if (invite) return { server: url.origin + invite[1], code: decodeURIComponent(invite[2]) };
    return { server: url.origin };
  }

  function link(text, href, kind) {
    const made = document.createElement("a");
    made.className = kind;
    made.href = href;
    made.textContent = text;
    return made;
  }

  function show(place) {
    const host = place.server.replace(/^https?:\/\//, "");
    const app = link("Get the app", "/start/app/", "");
    if (place.code) {
      const query = `server=${encodeURIComponent(place.server)}&code=${encodeURIComponent(place.code)}`;
      const page = `${place.server}/invite/${encodeURIComponent(place.code)}`;
      title.textContent = `Your invite to ${host}`;
      choices.replaceChildren(
        link("Open in the app", `slimm://join?${query}`, "btn main"),
        link("Continue in the browser", page, "btn"),
      );
      note.replaceChildren("Nothing happens? Then the app is not installed yet. ", app);
    } else {
      title.textContent = host;
      choices.replaceChildren(link("Open in the browser", `${place.server}/app/`, "btn main"));
      note.replaceChildren(
        `If this Space has no web version, use the app: choose "Connect to a Space" and enter ${host}. `,
        "Most Spaces also ask for an invite code. ",
        app,
      );
    }
    found.hidden = false;
    title.focus();
  }

  form.addEventListener("submit", function (event) {
    event.preventDefault();
    let place;
    try {
      place = read(field.value);
    } catch {
      place = "shape";
    }
    const problem = typeof place === "string";
    wrong.textContent = problem ? problems[place] : "";
    field.setAttribute("aria-invalid", String(problem));
    found.hidden = problem;
    if (problem) field.focus();
    else show(place);
  });
  form.hidden = false;
})();
