// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

// The plan step: the sizes and "by year" are links, so the choice stands in the address.
(function () {
  const box = document.getElementById("plans");
  const note = document.getElementById("plans-note");
  const list = document.getElementById("plan-list");
  const more = document.getElementById("more");
  const asked = new URLSearchParams(location.search);
  const people = /^\d{1,6}$/.test(asked.get("people") || "") ? Number(asked.get("people")) : 0;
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

  const texts = ["id", "name", "month", "year", "storage", "second_copy"];
  const numbers = ["good_for", "in_call"];
  function fits(plan) {
    return texts.every((key) => typeof plan[key] === "string") && numbers.every((key) => Number.isInteger(plan[key]));
  }

  function row(list, name, value) {
    const pair = make("div");
    pair.append(make("dt", name), make("dd", value));
    list.append(pair);
  }

  function card(plan, chosen) {
    const item = make("li", "", chosen ? "plan fits" : "plan");
    if (chosen) item.append(make("p", `Fits ${people.toLocaleString("en")} people`, "fits-note"));
    item.append(make("h3", plan.name));
    const price = make("p", "", "price");
    price.append(make("strong", plan[every]), ` a ${every}`);
    const facts = make("dl");
    row(facts, "Good for people", `about ${plan.good_for.toLocaleString("en")}`);
    row(facts, "Storage", plan.storage);
    row(facts, "People in a call", plan.in_call.toLocaleString("en"));
    row(facts, "Second copy", plan.second_copy);
    const go = make("a", `Choose ${plan.name}`, chosen ? "btn main" : "btn");
    go.href = signup({ plan: plan.id, every });
    item.append(price, facts, go);
    return item;
  }

  function mail(contact) {
    const body = [
      `People: ${people || ""}`,
      "Storage: ",
      "People in one call: ",
      `Discord server to bring along: ${box.dataset.signup.includes("from=discord") ? "yes" : "no"}`,
    ].join("\n");
    const link = make("a", "Write to us");
    link.href = `mailto:${contact}?subject=${encodeURIComponent("A larger Space")}&body=${encodeURIComponent(body)}`;
    more.replaceChildren("Need more, like 10,000 people or a lot of storage? ", link);
    more.hidden = false;
  }

  function show(answer) {
    if (!Array.isArray(answer.plans) || !answer.plans.length || !answer.plans.every(fits)) throw new Error("shape");
    const best = people && answer.plans.find((plan) => plan.good_for >= people);
    list.replaceChildren(...answer.plans.map((plan) => card(plan, plan === best)));
    note.textContent = people && !best
      ? "This is more than our plans are made for. Write to us and we find a way."
      : "How many people a plan is good for is an estimate.";
    if (/^[\w.+-]+@[\w.-]+$/.test(answer.contact || "")) mail(answer.contact);
    document.getElementById("every").hidden = false;
    document.getElementById("straight").hidden = true;
  }

  mark("people", people);
  mark("every", every);
  document.querySelector("#straight a").href = signup({ every });
  fetch(box.dataset.plans, { credentials: "omit" })
    .then((answer) => (answer.ok ? answer.json() : Promise.reject(new Error(String(answer.status)))))
    .then(show)
    .catch(() => {
      note.textContent = "The plans did not load here. The sign-up shows them too.";
    });
})();
