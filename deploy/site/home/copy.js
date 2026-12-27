// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// A copy button on every box of commands. Without it the text can still be selected.
(function () {
  if (!navigator.clipboard) return;
  const icon = (shape) =>
    `<svg class="icon" viewBox="0 0 24 24" aria-hidden="true">${shape}</svg>`;
  const COPY = icon('<rect width="14" height="14" x="8" y="8" rx="2"/><path d="M4 16a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2"/>');
  const DONE = icon('<path d="M20 6 9 17l-5-5"/>');

  // Boxes that are there to be read, such as the settings to fill in, are not named a command.
  for (const box of document.querySelectorAll('pre.commands[aria-label^="Command"]')) {
    const frame = document.createElement("div");
    const button = document.createElement("button");
    const said = document.createElement("span");
    let back;
    frame.className = "copyable";
    button.className = "copy";
    button.type = "button";
    button.setAttribute("aria-label", `Copy: ${box.getAttribute("aria-label")}`);
    button.innerHTML = COPY;
    said.className = "sr";
    said.setAttribute("role", "status");
    box.replaceWith(frame);
    frame.append(box, button, said);

    const hint = () => frame.classList.toggle("more", box.scrollWidth - box.clientWidth - box.scrollLeft > 4);
    box.addEventListener("scroll", hint, { passive: true });
    // Also tells when a box of another system or a closed row comes into view.
    new ResizeObserver(hint).observe(box);

    button.addEventListener("click", async () => {
      clearTimeout(back);
      try {
        await navigator.clipboard.writeText(box.textContent.trim());
        button.innerHTML = DONE;
        said.textContent = "Copied";
      } catch {
        getSelection().selectAllChildren(box);
        said.textContent = "Selected, copy it from the menu";
      }
      back = setTimeout(() => {
        button.innerHTML = COPY;
        said.textContent = "";
      }, 2000);
    });
  }
})();
