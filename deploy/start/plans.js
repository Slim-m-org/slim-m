// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// The plan step: the sizes and "by year" are links, so the choice stands in the address.
(function () {
  const box = document.getElementById("plans");
  const note = document.getElementById("plans-note");
  const list = document.getElementById("plan-list");
  const more = document.getElementById("more");
  const asked = new URLSearchParams(location.search);
  const people = /^\d{1,6}$/.test(asked.get("people") || "") ? Number(asked.get("people")) : 0;
  const sizes = Array.from(document.querySelectorAll("[data-people]"), (link) => Number(link.dataset.people));
  const size = people && (sizes.find((one) => one >= people) || sizes.at(-1));
  const every = asked.get("every") === "year" ? "year" : "month";

  function here(changes) {
    const kept = { every, ...(people && { people }), ...changes };
    return "?" + new URLSearchParams(kept);
  }

  function mark(name, chosen) {
    for (const link of document.querySelectorAll(`[data-${name}]`)) {
      link.href = here({ [name]: link.dataset[name] });
      if (link.dataset[name] === String(chosen)) link.setAttribute("aria-current", "true");
    }
  }

  function make(tag, text, kind) {
    const made = document.createElement(tag);
    if (text) made.textContent = text;
    if (kind) made.className = kind;
    return made;
  }

  function signup(extra) {
    const address = new URL(box.dataset.signup, location.href);
    if (people) address.searchParams.set("people", people);
    for (const [name, value] of Object.entries(extra)) address.searchParams.set(name, value);
    return address.href;
  }

  const texts = ["id", "name", "month", "year", "storage", "backups", "second_copy"];
  const numbers = ["good_for", "in_call"];
  function fits(plan) {
    return texts.every((key) => typeof plan[key] === "string") &&
      numbers.every((key) => Number.isInteger(plan[key]));
  }

  function row(list, name, value) {
    const pair = make("div");
    pair.append(make("dt", name), make("dd", value));
    list.append(pair);
  }

  function card(plan, chosen, calls) {
    const item = make("li", "", chosen ? "plan fits" : "plan");
    if (chosen) item.append(make("p", `Fits ${people.toLocaleString("en")} people`, "fits-note"));
    item.append(make("h3", plan.name));
    const price = make("p", "", "price");
    price.append(make("strong", plan[every]), ` a ${every}`);
    const facts = make("dl");
    row(facts, "People", `about ${plan.good_for.toLocaleString("en")}`);
    row(facts, "Storage", plan.storage);
    row(facts, "In one call", plan.in_call.toLocaleString("en") + (calls ? "" : " (coming)"));
    row(facts, "Backups", plan.backups);
    row(facts, "Live second copy", plan.second_copy);
    const go = make("a", `Choose ${plan.name}`, chosen ? "btn main" : "btn");
    go.href = signup({ plan: plan.id, every });
    item.append(price, facts, go);
    return item;
  }

  function mail(contact, most) {
    const body = [
      `People active in a normal week: ${people > most + 1 ? people : people > most ? `more than ${most}` : people || ""}`,
      "Storage: ",
      "People in one call: ",
      `Moving from Discord: ${box.dataset.signup.includes("from=discord") ? "yes" : "no"}`,
    ].join("\n");
    const link = make("a", "email us");
    link.href = `mailto:${contact}?subject=${encodeURIComponent("A larger Space")}&body=${encodeURIComponent(body)}`;
    more.querySelector("p").replaceChildren("For larger groups or extra storage, ", link, " and we'll work out a plan with you.");
    more.hidden = false;
  }

  function show(answer) {
    if (!Array.isArray(answer.plans) || !answer.plans.length || !answer.plans.every(fits)) throw new Error("shape");
    const plans = answer.plans;
    const best = people && answer.plans.find((plan) => plan.good_for >= people);
    const beyond = people && !best;
    // On a phone the plan that fits stands first, and the reading order follows.
    const narrow = matchMedia("(max-width: 47.99rem)");
    const place = () => {
      const order = narrow.matches && best ? [best, ...plans.filter((plan) => plan !== best)] : plans;
      list.replaceChildren(...order.map((plan) => card(plan, plan === best, answer.calls !== false)));
    };
    place();
    narrow.addEventListener("change", place);
    note.textContent = beyond
      ? "That's more than our largest plan is made for."
      : "Members and messages are never limited. The group sizes are estimates.";
    const copy = document.getElementById("copy-note");
    copy.hidden = false;
    if (!beyond) copy.after(more);
    if (/^[\w.+-]+@[\w.-]+$/.test(answer.contact || "")) mail(answer.contact, plans.at(-1).good_for);
    document.getElementById("every").hidden = false;
    document.getElementById("straight").hidden = true;
  }

  mark("people", size);
  mark("every", every);
  document.querySelector("#straight a").href = signup({ every });
  fetch(box.dataset.plans, { credentials: "omit" })
    .then((answer) => (answer.ok ? answer.json() : Promise.reject(new Error(String(answer.status)))))
    .then(show)
    .catch(() => {
      note.textContent = "The plans didn't load. You can see them on the sign-up page.";
    });
})();
