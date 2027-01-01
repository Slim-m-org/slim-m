# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""When "Nothing opened?" shows under "Open in app", and what the page says about the web client.

The words come after two seconds in which the page had the person's attention, and again after a return to it. The times
are the ones measured in Firefox and Chrome: a question of the browser takes the front away for as long as it is up, a yes
brings it back for a moment before the app takes it again, and a missing app leaves no trace at all.
"""
import json
import shutil
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ONE = ROOT / "crates/slimm-server/src/http/open_app.js"
COPY = ROOT / "deploy/site/home/open-app.js"
WEB = ROOT / "crates/slimm-server/src/http/open_web.js"

FAKE_BROWSER = """
const [, file, phone, steps] = process.argv;
let now = 0, timers = [], front = true, inWords = false;
const heard = {}, root = { dataset: {} };
Object.assign(globalThis, {
  matchMedia: (query) => ({ matches: query.includes("coarse") === (phone === "phone") }),
  document: { documentElement: root, hasFocus: () => front,
    get activeElement() { return { closest: (css) => (inWords && css === ".nothing" ? {} : null) }; } },
  addEventListener: (name, run) => { (heard[name] ??= []).push(run); },
  setTimeout: (run, wait) => timers.push({ run, at: now + wait }),
  clearTimeout: (id) => { if (id) timers[id - 1] = null; },
});
Date.now = () => 1.8e12 + now;
const until = (at) => {
  for (;;) {
    const next = timers.filter((one) => one && one.at <= at).sort((a, b) => a.at - b.at)[0];
    if (!next) break;
    timers[timers.indexOf(next)] = null;
    now = next.at;
    next.run();
  }
  now = at;
};
require(file);
const seen = JSON.parse(steps).map(([at, what]) => {
  until(at);
  if (what === "blur" || what === "focus") front = what === "focus";
  if (what === "tab") inWords = true;
  const link = { closest: (css) => (what === "press" && css.includes("slimm:") ? link : null) };
  if (what === "press" || what === "press elsewhere") heard.click?.forEach((run) => run({ target: link }));
  else heard[what]?.forEach((run) => run({}));
  return root.dataset.opens ?? "always";
});
console.log(JSON.stringify(seen));
"""


@unittest.skipUnless(shutil.which("node"), "needs node")
class NothingOpened(unittest.TestCase):
    def look(self, *steps: tuple[int, str], device: str = "computer") -> list[str]:
        run = subprocess.run(["node", "-e", FAKE_BROWSER, ONE, device, json.dumps(steps)],
                             capture_output=True, text=True, check=True)
        return json.loads(run.stdout)

    def test_a_page_at_rest_says_nothing(self) -> None:
        self.assertEqual(self.look((0, "look"), (60_000, "look"), (61_000, "press elsewhere"), (65_000, "look")), ["quiet"] * 4)

    def test_firefox_without_the_app_gives_no_sign_so_two_seconds_do(self) -> None:
        self.assertEqual(self.look((0, "press"), (1_900, "look"), (2_100, "look")), ["quiet", "quiet", "nothing"])

    def test_no_word_while_the_question_of_the_browser_is_up(self) -> None:
        self.assertEqual(self.look((0, "press"), (100, "blur"), (9_000, "look")), ["quiet"] * 3)

    def test_two_seconds_after_the_question_was_refused_or_led_nowhere(self) -> None:
        self.assertEqual(self.look((0, "press"), (300, "blur"), (5_000, "focus"), (6_900, "look"), (7_100, "look")),
                         ["quiet"] * 4 + ["nothing"])

    def test_two_seconds_and_no_sooner(self) -> None:
        self.assertEqual(self.look((0, "press"), (1_999, "look"), (2_000, "look")), ["quiet", "quiet", "nothing"])

    def test_a_question_that_was_read_for_long_and_refused_is_answered_too(self) -> None:
        self.assertEqual(self.look((0, "press"), (100, "blur"), (59_000, "focus"), (60_900, "look"), (61_100, "look")),
                         ["quiet"] * 4 + ["nothing"])

    def test_no_word_next_to_the_app_that_opened(self) -> None:
        self.assertEqual(self.look((0, "press"), (100, "blur"), (1_800, "focus"), (3_000, "blur"), (50_000, "look")), ["quiet"] * 5)

    def test_what_took_the_front_after_the_question_is_not_known_so_a_return_asks(self) -> None:
        self.assertEqual(self.look((0, "press"), (100, "blur"), (1_800, "focus"), (3_000, "blur"), (30_000, "focus"), (32_100, "look")),
                         ["quiet"] * 5 + ["nothing"])

    def test_an_app_that_was_slow_takes_the_words_away_again(self) -> None:
        self.assertEqual(self.look((0, "press"), (2_100, "look"), (2_900, "blur"), (50_000, "look")), ["quiet", "nothing", "quiet", "quiet"])

    def test_a_look_at_another_window_brings_them_back(self) -> None:
        for back in (5_000, 600_000):
            self.assertEqual(self.look((0, "press"), (2_100, "look"), (3_000, "blur"), (back, "focus"), (back + 2_100, "look")),
                             ["quiet", "nothing", "quiet", "quiet", "nothing"])

        self.assertEqual(self.look((0, "press"), (2_100, "blur"), (4_000, "focus"), (5_000, "blur"), (600_000, "focus"), (602_100, "look"))[-1], "nothing")

    def test_who_was_away_for_over_a_minute_was_in_the_app(self) -> None:
        self.assertEqual(self.look((0, "press"), (500, "blur"), (61_000, "focus"), (65_000, "look"), (66_000, "blur"), (67_000, "focus"), (70_000, "look")),
                         ["quiet"] * 7)
        self.assertEqual(self.look((0, "press"), (500, "blur"), (60_000, "focus"), (62_100, "look"))[-1], "nothing")

    def test_a_press_after_that_asks_again(self) -> None:
        self.assertEqual(self.look((0, "press"), (500, "blur"), (90_000, "focus"), (91_000, "press"), (93_100, "look"))[-1], "nothing")
        self.assertEqual(self.look((0, "press"), (2_100, "press"), (2_500, "blur"), (90_000, "focus"), (95_000, "look"))[-1], "quiet")

    def test_whoever_stands_in_the_words_with_the_keyboard_keeps_the_place(self) -> None:
        self.assertEqual(self.look((0, "press"), (2_100, "tab"), (3_000, "blur"), (9_000, "focus"), (9_100, "look")),
                         ["quiet", "nothing", "nothing", "nothing", "nothing"])

    def test_coming_and_going_without_a_press_says_nothing(self) -> None:
        self.assertEqual(self.look((0, "blur"), (1_000, "focus"), (9_000, "look")), ["quiet"] * 3)

    def test_another_address_starts_with_nothing_pressed(self) -> None:
        self.assertEqual(self.look((0, "press"), (1_000, "submit"), (2_100, "look"), (3_000, "blur"), (4_000, "focus"), (9_000, "look")),
                         ["quiet"] * 6)
        self.assertEqual(self.look((0, "press"), (2_100, "look"), (3_000, "submit")), ["quiet", "nothing", "quiet"])

    def test_a_second_press_starts_over(self) -> None:
        self.assertEqual(self.look((0, "press"), (2_100, "look"), (4_000, "press"), (5_900, "look"), (6_100, "look")),
                         ["quiet", "nothing", "quiet", "quiet", "nothing"])
        self.assertEqual(self.look((0, "press"), (1_500, "press"), (3_400, "look"), (3_600, "look")), ["quiet"] * 3 + ["nothing"])

    def test_a_phone_tells_a_page_nothing_so_there_it_always_stands(self) -> None:
        self.assertEqual(self.look((0, "look"), (10, "press"), (5_000, "look"), device="phone"), ["always"] * 3)


FAKE_PAGE = """
const [, file, hash, skips, answer, steps] = process.argv;
const told = JSON.parse(answer);
let now = 0, timers = [], went = null;
const heard = {}, root = { dataset: {} };
const after = (wait, run) => timers.push({ run, at: now + wait });
Object.assign(globalThis, {
  document: { documentElement: root, getElementById: (id) => (id === "web" ? { href: "/app/#/there", dataset: skips ? { skips: "" } : {} } : null) },
  location: { hash, replace: (to) => { went = to; } },
  addEventListener: (name, run) => { (heard[name] ??= []).push(run); },
  setTimeout: (run, wait) => after(wait, run),
  fetch: (path) => new Promise((give, fail) => {
    if (path !== "/app/version.json") throw new Error(path);
    if (told.after === undefined) return;
    after(told.after, () => (told.status ? give({ ok: told.status === 200, status: told.status,
      text: async () => { if (told.cut) throw new TypeError("cut off"); return told.body ?? ""; } }) : fail(new TypeError("no line"))));
  }),
});
const until = async (at) => {
  for (;;) {
    for (let turn = 0; turn < 9; turn++) await null;
    const next = timers.sort((a, b) => a.at - b.at)[0];
    if (!next || next.at > at) break;
    timers.shift(); now = next.at; next.run();
  }
  now = at;
};
require(file);
(async () => {
  const seen = [];
  for (const [at, what] of JSON.parse(steps)) {
    await until(at);
    heard[what]?.forEach((run) => run({}));
    seen.push([root.dataset.web ?? "waits", root.dataset.asked ?? null, went]);
  }
  console.log(JSON.stringify(seen));
})();
"""
SERVED = {"after": 100, "status": 200, "body": '{"version":"0.175.0","build":"1"}'}


@unittest.skipUnless(shutil.which("node"), "needs node")
class OpenInWeb(unittest.TestCase):
    def look(self, answer: dict, *steps: tuple[int, str], asked: str = "", skips: bool = True) -> list[list]:
        run = subprocess.run(["node", "-e", FAKE_PAGE, WEB, asked, "skips" if skips else "", json.dumps(answer), json.dumps(steps or [(9_000, "look")])],
                             capture_output=True, text=True, check=True)
        return json.loads(run.stdout)

    def test_the_button_waits_for_the_answer_and_then_stands(self) -> None:
        self.assertEqual(self.look(SERVED, (50, "look"), (150, "look")), [["waits", None, None], ["yes", None, None]])

    def test_any_answer_without_a_web_client_takes_it_away(self) -> None:
        # 502 is what the self-host proxy says where the web client is switched off.
        for answer in ({"status": 404}, {"status": 502}, {"status": 200, "body": "<!doctype html>"}, {"status": 200, "body": "null"},
                       {"status": 200, "body": "{}"}, {"status": 200, "body": '{"build":7}'}, {"status": 404, "body": SERVED["body"]}):
            self.assertEqual(self.look({"after": 100, **answer}), [["no", None, None]], answer)

    def test_a_line_that_broke_says_nothing_about_the_web_client(self) -> None:
        for answer in ({"after": 100}, {"after": 100, "status": 200, "cut": True}):
            self.assertEqual(self.look(answer), [["yes", None, None]], answer)

    def test_no_answer_for_five_seconds_shows_it_and_a_late_one_moves_nothing(self) -> None:
        self.assertEqual(self.look({}, (4_900, "look"), (5_100, "look")), [["waits", None, None], ["yes", None, None]])
        self.assertEqual(self.look({"after": 7_000, "status": 404}), [["yes", None, None]])
        self.assertEqual(self.look({**SERVED, "after": 7_000}, asked="#web"), [["yes", "web", None]])

    def test_who_asked_for_the_web_goes_straight_on(self) -> None:
        self.assertEqual(self.look(SERVED, asked="#web"), [["yes", "web", "/app/#/there"]])
        self.assertEqual(self.look(SERVED, asked="#other"), [["yes", None, None]])

    def test_who_asked_for_it_in_vain_stays_and_can_be_told_why(self) -> None:
        self.assertEqual(self.look({"after": 100, "status": 404}, (50, "look"), (150, "look"), asked="#web"),
                         [["waits", "web", None], ["no", "web", None]])

    def test_who_asked_for_it_on_a_broken_line_stays(self) -> None:
        self.assertEqual(self.look({"after": 100}, asked="#web"), [["yes", "web", None]])

    def test_a_press_before_the_answer_is_what_counts(self) -> None:
        self.assertEqual(self.look(SERVED, (50, "click"), (150, "look"), asked="#web")[-1], ["yes", "web", None])

    def test_a_page_that_finishes_something_never_goes_on_by_itself(self) -> None:
        self.assertEqual(self.look(SERVED, asked="#web", skips=False), [["yes", None, None]])


class OneScript(unittest.TestCase):
    def test_the_site_has_the_same_script_as_the_pages_of_the_server(self) -> None:
        self.assertEqual(COPY.read_bytes(), ONE.read_bytes(), f"copy {ONE.relative_to(ROOT)} to {COPY.relative_to(ROOT)}")


if __name__ == "__main__":
    unittest.main()
