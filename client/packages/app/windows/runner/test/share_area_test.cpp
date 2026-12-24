// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Run by scripts/lib/test_windows_runner_logic.py; no Windows headers needed.
#include <cstdio>
#include <vector>

#include "../screen_overlay_share_area.h"

namespace {

using slimm_overlay::Box;
using slimm_overlay::DesktopWindow;

int g_failures = 0;

#define CHECK(condition)                                                   \
  do {                                                                     \
    if (!(condition)) {                                                    \
      std::fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); \
      ++g_failures;                                                        \
    }                                                                      \
  } while (0)

DesktopWindow Shared(Box box) { return {box, true}; }
DesktopWindow Other(Box box) { return {box, false}; }

long AreaOf(const std::vector<Box>& boxes) {
  long area = 0;
  for (const Box& b : boxes) area += (b.right - b.left) * (b.bottom - b.top);
  return area;
}

void AnApplicationIsTheBoxAroundItsWindows() {
  const Box around = slimm_overlay::SharedBounds(
      {Shared({100, 50, 500, 400}), Other({0, 0, 4000, 4000}), Shared({-1920, 300, -900, 900})});
  CHECK((around == Box{-1920, 50, 500, 900}));
}

void NoSharedWindowIsNowhere() {
  CHECK(slimm_overlay::SharedBounds({Other({0, 0, 100, 100})}).empty());
  CHECK(slimm_overlay::WithShareBars(Box{}).empty());
}

void ASmallApplicationIsSentWithBars() {
  CHECK((slimm_overlay::WithShareBars({100, 100, 300, 200}) == Box{40, 60, 360, 240}));
  CHECK((slimm_overlay::WithShareBars({0, 0, 800, 600}) == Box{0, 0, 800, 600}));
}

void AWindowInFrontHidesOnlyWhatItCovers() {
  const auto covered = slimm_overlay::CoveredParts(
      {Other({50, 50, 150, 150}), Shared({0, 0, 100, 100}), Other({0, 0, 1000, 1000})});
  CHECK(covered.size() == 1);
  CHECK((covered[0] == Box{50, 50, 100, 100}));
}

void AnUncoveredWindowHidesNothing() {
  CHECK(slimm_overlay::CoveredParts({Shared({0, 0, 100, 100}), Other({0, 0, 100, 100})}).empty());
}

void ASharedWindowInFrontOfACoveredOneStaysClear() {
  // Front to back: a shared dialog, someone else's window over all of it, the shared main window.
  const auto covered = slimm_overlay::CoveredParts(
      {Shared({40, 40, 60, 60}), Other({0, 0, 100, 100}), Shared({0, 0, 100, 100})});
  CHECK(AreaOf(covered) == 100 * 100 - 20 * 20);
}

void AShareThatStaysOnTopIsNotFoughtOver() {
  slimm_overlay::RaisePace pace;
  int raised = 0;
  // Ten looks a second for three seconds, from just after the clock's start.
  for (unsigned long long now = 5; now < 3005; now += 100) raised += pace.Allow(now) ? 1 : 0;
  CHECK(raised == 3);
  CHECK(slimm_overlay::RaisePace().Allow(0));
}

}  // namespace

int main() {
  AShareThatStaysOnTopIsNotFoughtOver();
  AnApplicationIsTheBoxAroundItsWindows();
  NoSharedWindowIsNowhere();
  ASmallApplicationIsSentWithBars();
  AWindowInFrontHidesOnlyWhatItCovers();
  AnUncoveredWindowHidesNothing();
  ASharedWindowInFrontOfACoveredOneStaysClear();
  return g_failures == 0 ? 0 : 1;
}
