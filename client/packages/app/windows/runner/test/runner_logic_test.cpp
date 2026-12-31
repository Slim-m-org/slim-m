// Run by scripts/lib/test_windows_runner_logic.py; no Windows headers needed.
#include <cstdint>
#include <cstdio>
#include <set>
#include <string>
#include <vector>

#include "../bounded_retry.h"
#include "../clipboard_image_limits.h"
#include "../fullscreen_step.h"
#include "../hotkey_modifiers.h"
#include "../link_handoff.h"
#include "../popout_full_screen.h"
#include "../startup_handoff.h"
#include "../web_app_geometry.h"
#include "../youtube_player_geometry.h"

namespace {

int g_failures = 0;

#define CHECK(condition)                                                   \
  do {                                                                     \
    if (!(condition)) {                                                    \
      std::fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); \
      ++g_failures;                                                        \
    }                                                                      \
  } while (0)

constexpr uint32_t kM = 0x4D;
constexpr uint32_t kV = 0x56;

slimm::Modifiers Mods(bool ctrl, bool alt, bool shift, bool meta) {
  slimm::Modifiers mods;
  mods.ctrl = ctrl;
  mods.alt = alt;
  mods.shift = shift;
  mods.meta = meta;
  return mods;
}

slimm::Chord Toggle(bool ctrl, bool alt, bool shift, bool meta) {
  slimm::Chord chord;
  chord.wanted = Mods(ctrl, alt, shift, meta);
  return chord;
}

slimm::Chord HoldToTalk() {
  slimm::Chord chord;
  chord.shift_optional = true;
  return chord;
}

void ATogglesShiftIsExact() {
  const slimm::Chord mute = Toggle(true, false, false, false);
  const slimm::Chord deafen = Toggle(true, false, true, false);
  CHECK(slimm::ModifiersMatch(kM, mute, Mods(true, false, false, false)));
  CHECK(!slimm::ModifiersMatch(kM, mute, Mods(true, false, true, false)));
  CHECK(slimm::ModifiersMatch(kM, deafen, Mods(true, false, true, false)));
  CHECK(!slimm::ModifiersMatch(kM, deafen, Mods(true, false, false, false)));
}

void AToggleNeedsEveryModifierItNames() {
  const slimm::Chord chord = Toggle(true, true, false, true);
  CHECK(slimm::ModifiersMatch(kM, chord, Mods(true, true, false, true)));
  CHECK(!slimm::ModifiersMatch(kM, chord, Mods(true, true, false, false)));
  CHECK(!slimm::ModifiersMatch(kM, chord, Mods(false, true, false, true)));
  CHECK(!slimm::ModifiersMatch(kM, chord, Mods(true, false, false, true)));
}

void AnExtraCtrlAltOrMetaBlocksABareKey() {
  const slimm::Chord bare = Toggle(false, false, false, false);
  CHECK(slimm::ModifiersMatch(kV, bare, Mods(false, false, false, false)));
  CHECK(!slimm::ModifiersMatch(kV, bare, Mods(true, false, false, false)));
  CHECK(!slimm::ModifiersMatch(kV, bare, Mods(false, true, false, false)));
  CHECK(!slimm::ModifiersMatch(kV, bare, Mods(false, false, false, true)));
}

void HoldToTalkIgnoresAHeldShiftButNotOtherModifiers() {
  const slimm::Chord hold = HoldToTalk();
  CHECK(slimm::ModifiersMatch(kV, hold, Mods(false, false, false, false)));
  CHECK(slimm::ModifiersMatch(kV, hold, Mods(false, false, true, false)));
  CHECK(!slimm::ModifiersMatch(kV, hold, Mods(true, false, true, false)));
  CHECK(!slimm::ModifiersMatch(kV, hold, Mods(false, true, false, false)));
}

void AnOptionalShiftStillNeedsShiftWhenTheChordNamesIt() {
  slimm::Chord chord = HoldToTalk();
  chord.wanted.shift = true;
  CHECK(slimm::ModifiersMatch(kV, chord, Mods(false, false, true, false)));
  CHECK(!slimm::ModifiersMatch(kV, chord, Mods(false, false, false, false)));
}

void AModifierKeyBoundOnItsOwnIsNotComparedWithItself() {
  const slimm::Chord bare = Toggle(false, false, false, false);
  CHECK(slimm::ModifiersMatch(slimm::kVkLeftShift, bare,
                              Mods(false, false, true, false)));
  CHECK(slimm::ModifiersMatch(slimm::kVkRightControl, bare,
                              Mods(true, false, false, false)));
  CHECK(slimm::ModifiersMatch(slimm::kVkLeftMenu, bare,
                              Mods(false, true, false, false)));
  CHECK(slimm::ModifiersMatch(slimm::kVkRightWin, bare,
                              Mods(false, false, false, true)));
}

void AModifierKeyStillRejectsADifferentHeldModifier() {
  const slimm::Chord bare = Toggle(false, false, false, false);
  CHECK(!slimm::ModifiersMatch(slimm::kVkLeftShift, bare,
                               Mods(true, false, true, false)));
  CHECK(!slimm::ModifiersMatch(slimm::kVkRightControl, bare,
                               Mods(true, false, true, false)));
}

void AKeyEventSurvivesPacking() {
  for (uint32_t bits = 0; bits < 32; ++bits) {
    slimm::KeyEvent event;
    event.down = (bits & 1u) != 0;
    event.held = Mods((bits & 2u) != 0, (bits & 4u) != 0, (bits & 8u) != 0,
                      (bits & 16u) != 0);
    const slimm::KeyEvent back =
        slimm::UnpackKeyEvent(slimm::PackKeyEvent(event));
    CHECK(back.down == event.down);
    CHECK(back.held.ctrl == event.held.ctrl);
    CHECK(back.held.alt == event.held.alt);
    CHECK(back.held.shift == event.held.shift);
    CHECK(back.held.meta == event.held.meta);
  }
}

void ARetryStopsAtTheFirstSuccess() {
  int attempts = 0;
  int waits = 0;
  const bool ok = slimm::RetryWithWaits(
      7, [&attempts] { return ++attempts == 3; }, [&waits] { ++waits; });
  CHECK(ok);
  CHECK(attempts == 3);
  CHECK(waits == 2);
}

void ARetryThatNeverSucceedsWaitsOneLessThanItTries() {
  int attempts = 0;
  int waits = 0;
  const bool ok = slimm::RetryWithWaits(
      7, [&attempts] { ++attempts; return false; }, [&waits] { ++waits; });
  CHECK(!ok);
  CHECK(attempts == 7);
  CHECK(waits == 6);
}

void AFirstTrySuccessNeverWaits() {
  int waits = 0;
  CHECK(slimm::RetryWithWaits(7, [] { return true; }, [&waits] { ++waits; }));
  CHECK(waits == 0);
}

void ASingleAttemptNeverWaits() {
  int waits = 0;
  CHECK(!slimm::RetryWithWaits(1, [] { return false; }, [&waits] { ++waits; }));
  CHECK(waits == 0);
}

const std::wstring kRoot = L"C:\\Users\\Ann\\AppData\\Local\\slim-m";

bool InLayout(const std::wstring& path) {
  static const std::set<std::wstring> files = {kRoot + L"\\slim-m.exe",
                                               kRoot + L"\\current"};
  return files.count(path) != 0;
}

bool Nothing(const std::wstring&) { return false; }

void ALinkForwardsToACopyFromAnotherVersionFolder() {
  CHECK(slimm::IsSameApp(kRoot + L"\\app-0.130.95\\slimm_app.exe",
                         kRoot + L"\\APP-0.131.0\\SLIMM_APP.EXE"));
  CHECK(slimm::IsSameApp(L"D:/zip/slimm_app.exe", kRoot + L"\\slimm_app.exe"));
  CHECK(!slimm::IsSameApp(L"C:\\other\\flutter_app.exe",
                          kRoot + L"\\app-1\\slimm_app.exe"));
  CHECK(!slimm::IsSameApp(L"", kRoot + L"\\app-1\\slimm_app.exe"));
}

void OnlyASlimmArgumentIsALink() {
  CHECK(slimm::FindLinkArgument({L"--relaunch", L"SLIMM://spotify-callback?code=c"}) ==
        L"SLIMM://spotify-callback?code=c");
  CHECK(slimm::FindLinkArgument({L"--relaunch"}).empty());
  CHECK(slimm::FindLinkArgument({L"https://example.com", L"slim"}).empty());
}

void AnInstalledCopyRegistersItsLauncher() {
  CHECK(slimm::LinkHandlerFor(kRoot + L"\\app-0.131.0\\slimm_app.exe",
                              InLayout) == kRoot + L"\\slim-m.exe");
}

void TheRunFolderRegistersItsLauncher() {
  CHECK(slimm::LinkHandlerFor(kRoot + L"\\app\\slimm_app.exe", InLayout) ==
        kRoot + L"\\slim-m.exe");
  const std::wstring lookalike = kRoot + L"\\apps\\slimm_app.exe";
  CHECK(slimm::LinkHandlerFor(lookalike, InLayout) == lookalike);
}

void APinnedRunFolderCopyGoesThroughTheLauncher() {
  const std::wstring pinned = kRoot + L"\\app\\slimm_app.exe";
  CHECK(slimm::LauncherToHandTo(pinned, false, false, InLayout) ==
        kRoot + L"\\slim-m.exe");
  CHECK(slimm::LauncherToHandTo(pinned, true, false, InLayout).empty());
  CHECK(slimm::LauncherToHandTo(pinned, false, false, Nothing).empty());
  CHECK(slimm::LauncherToHandTo(kRoot + L"\\app-0.131.0\\slimm_app.exe", false,
                                false, InLayout)
            .empty());
  CHECK(slimm::LauncherToHandTo(L"C:\\zip\\app\\slimm_app.exe", false, false,
                                InLayout)
            .empty());
}

void APinBesideARunningCopyOnlyHandsFocusOver() {
  CHECK(slimm::LauncherToHandTo(kRoot + L"\\app\\slimm_app.exe", false, true,
                                InLayout)
            .empty());
}

void TheHandOverNamesTheCopyTheLauncherWaitsFor() {
  CHECK(slimm::HandoffCommandLine(kRoot + L"\\slim-m.exe", 4321, L"slimm://x") ==
        L"\"" + kRoot + L"\\slim-m.exe\" --from-run-folder=4321 slimm://x");
  CHECK(slimm::HandoffCommandLine(L"l.exe", 7, L"") ==
        L"\"l.exe\" --from-run-folder=7");
}

void ACopyOutsideTheLayoutRegistersItself() {
  const std::wstring unzipped = L"C:\\Users\\Ann\\Downloads\\slim-m\\slimm_app.exe";
  CHECK(slimm::LinkHandlerFor(unzipped, InLayout) == unzipped);
  const std::wstring no_launcher = kRoot + L"\\app-0.131.0\\slimm_app.exe";
  CHECK(slimm::LinkHandlerFor(no_launcher, Nothing) == no_launcher);
  CHECK(slimm::LinkHandlerFor(L"slimm_app.exe", InLayout) == L"slimm_app.exe");
}

void TheOpenCommandMatchesTheSetup() {
  CHECK(slimm::OpenCommandFor(kRoot + L"\\slim-m.exe") ==
        L"\"" + kRoot + L"\\slim-m.exe\" \"%1\"");
}

void ASecondPressSoonAndNearIsADoubleClick() {
  slimm::Click first = {1000, 100, 100};
  CHECK(slimm::IsDoubleClick(first, {1400, 102, 101}, 500, 4, 4));
  CHECK(!slimm::IsDoubleClick(first, {1600, 100, 100}, 500, 4, 4));
  CHECK(!slimm::IsDoubleClick(first, {1100, 110, 100}, 500, 4, 4));
}

void AClearedPressNeverStartsADoubleClick() {
  CHECK(!slimm::IsDoubleClick(slimm::Click{}, {10, 0, 0}, 500, 4, 4));
  CHECK(!slimm::IsDoubleClick({1000, 0, 0}, {900, 0, 0}, 500, 4, 4));
}

void OnlyTheHostPageStaysInThePlayer() {
  CHECK(slimm::IsYoutubeHostUrl(L"https://top.npcserver.slimm/youtube_host.html"));
  CHECK(!slimm::IsYoutubeHostUrl(L"https://www.youtube.com/watch?v=x"));
  CHECK(!slimm::IsYoutubeHostUrl(L"https://top.npcserver.slimm.evil.example/"));
}

void OnlyWebLinksReachTheBrowser() {
  CHECK(slimm::IsWebUrl(L"https://www.youtube.com/watch?v=x"));
  CHECK(!slimm::IsWebUrl(L"http://example.com"));
  CHECK(!slimm::IsWebUrl(L"file:///C:/Windows/system32/calc.exe"));
  CHECK(!slimm::IsWebUrl(L"ms-settings:"));
}

void ClipboardImagesPastTheServersPixelCapAreRefused() {
  CHECK(!slimm::ClipboardImageTooLarge(6324, 6324));
  CHECK(slimm::ClipboardImageTooLarge(6325, 6325));
  CHECK(slimm::ClipboardImageTooLarge(40000, 40000));
  CHECK(slimm::ClipboardImageTooLarge(0, 10));
  CHECK(slimm::ClipboardImageTooLarge(4294967295u, 9));
}

void TheWebAppRectScalesBothEdges() {
  const slimm::PixelRect rect = slimm::ScaleBounds(10.5, 20, 100.25, 50, 1.5);
  CHECK(rect.x == 16 && rect.y == 30);
  CHECK(rect.width == 150 && rect.height == 75);
  const slimm::PixelRect a = slimm::ScaleBounds(0, 0, 33.3, 10, 1.25);
  const slimm::PixelRect b = slimm::ScaleBounds(33.3, 0, 10, 10, 1.25);
  CHECK(a.x + a.width == b.x);
}

void ABadWebAppRectIsEmptyOrUnscaled() {
  CHECK(slimm::ScaleBounds(0, 0, -5, 10, 1).width == 0);
  CHECK(slimm::ScaleBounds(NAN, 0, 10, 10, 1).height == 0);
  CHECK(slimm::ScaleBounds(INFINITY, 0, 10, 10, 1).width == 0);
  CHECK(slimm::ScaleBounds(1, 2, 30, 40, 0).width == 30);
  CHECK(slimm::ScaleBounds(1, 2, 30, 40, -2).height == 40);
}

void OnlyHttpAndHttpsLinksOpenInTheWebApp() {
  CHECK(slimm::IsWebAppUrl("https://example.com/web-apps/a/b#t=1&s=wss%3A%2F%2Fx"));
  CHECK(slimm::IsWebAppUrl("HTTP://localhost:8080/x"));
  CHECK(!slimm::IsWebAppUrl("file:///etc/passwd"));
  CHECK(!slimm::IsWebAppUrl("javascript:alert(1)"));
  CHECK(!slimm::IsWebAppUrl("ftp://example.com/"));
  CHECK(!slimm::IsWebAppUrl("https://"));
  CHECK(!slimm::IsWebAppUrl("https:///path"));
  CHECK(!slimm::IsWebAppUrl("https://user:pw@example.com/"));
  CHECK(!slimm::IsWebAppUrl("https://exa mple.com/"));
  CHECK(!slimm::IsWebAppUrl("https://example.com/\n"));
  CHECK(!slimm::IsWebAppUrl("//example.com/"));
  CHECK(!slimm::IsWebAppUrl(""));
}

void OnlyTheOpenedLinkMayNavigate() {
  const std::string opened = "https://Example.com:443/web-apps/a/b#t=secret&s=x";
  CHECK(slimm::IsOpenedWebAppUrl(opened, "https://example.com/web-apps/a/b"));
  CHECK(slimm::IsOpenedWebAppUrl(opened, "https://example.com/web-apps/a/b#other"));
  CHECK(!slimm::IsOpenedWebAppUrl(opened, "https://example.com/web-apps/a/c"));
  CHECK(!slimm::IsOpenedWebAppUrl(opened, "https://example.com/web-apps/a/b?x=1"));
  CHECK(!slimm::IsOpenedWebAppUrl(opened, "http://example.com/web-apps/a/b"));
  CHECK(!slimm::IsOpenedWebAppUrl(opened, "https://evil.example/web-apps/a/b"));
  CHECK(!slimm::IsOpenedWebAppUrl(opened, "about:blank"));
  CHECK(!slimm::IsOpenedWebAppUrl(opened, "javascript:1"));
  CHECK(!slimm::IsOpenedWebAppUrl("", ""));
  CHECK(slimm::IsOpenedWebAppUrl("https://host", "https://host/"));
  CHECK(slimm::IsOpenedWebAppUrl("http://h:80?q=1", "http://h/?q=1"));
  CHECK(!slimm::IsOpenedWebAppUrl("http://h:8080/", "http://h/"));
}

constexpr uint32_t kFullScreenStyle = 0x17CA0000;
constexpr uint32_t kMaximizedStyle = 0x17CF0000;

// What window_manager's SetFullScreen asks for: a move that keeps the size, then a size that keeps the place.
std::vector<long> WidthsEnteringFullScreen(long width,
                                           const slimm::MonitorArea& monitor) {
  slimm::WindowStep move;
  move.x = monitor.left;
  move.y = monitor.top;
  move.moves = true;
  slimm::WindowStep size;
  size.width = monitor.right - monitor.left;
  size.height = monitor.bottom - monitor.top;
  size.sizes = true;
  std::vector<long> widths;
  for (slimm::WindowStep step : {move, size}) {
    slimm::SizeFullScreenMove(kFullScreenStyle, monitor, &step);
    if (step.sizes) width = step.width;
    widths.push_back(width);
  }
  return widths;
}

void EnteringFullScreenNeverPassesThroughTheOldSize() {
  // A maximised window hangs over its monitor's edges while its view already has the monitor's size.
  CHECK((WidthsEnteringFullScreen(1936, {0, 0, 1920, 1080}) ==
         std::vector<long>{1920, 1920}));
  CHECK((WidthsEnteringFullScreen(1942, {1280, 0, 3200, 1080}) ==
         std::vector<long>{1920, 1920}));
}

void OnlyTheFullScreenMoveIsSized() {
  const slimm::MonitorArea monitor{0, 0, 1920, 1080};
  slimm::WindowStep to_corner;
  to_corner.moves = true;
  slimm::WindowStep step = to_corner;
  CHECK(!slimm::SizeFullScreenMove(kMaximizedStyle, monitor, &step));
  CHECK(!slimm::SizeFullScreenMove(kFullScreenStyle | slimm::kMaximizeBox,
                                   monitor, &step));
  step.x = 40;
  CHECK(!slimm::SizeFullScreenMove(kFullScreenStyle, monitor, &step));
  step = to_corner;
  step.sizes = true;
  step.width = 400;
  CHECK(!slimm::SizeFullScreenMove(kFullScreenStyle, monitor, &step));
  CHECK(step.width == 400);
  step = slimm::WindowStep{};
  CHECK(!slimm::SizeFullScreenMove(kFullScreenStyle, monitor, &step));
}

}  // namespace

void TestPendingLinks() {
  slimm::PendingLinks pending;
  std::vector<std::string> delivered;
  auto deliver = [&](std::string link) { delivered.push_back(link); };
  CHECK(pending.Offer("slimm://a", deliver));
  CHECK(pending.Offer("slimm://b", deliver));
  CHECK(delivered.empty());
  const std::vector<std::string> held = pending.StartListening();
  CHECK((held == std::vector<std::string>{"slimm://a", "slimm://b"}));
  CHECK(pending.Offer("slimm://c", deliver));
  CHECK((delivered == std::vector<std::string>{"slimm://c"}));
  CHECK(pending.StartListening().empty());

  slimm::PendingLinks flooded;
  for (std::size_t i = 0; i < slimm::PendingLinks::kLimit; ++i) {
    CHECK(flooded.Offer("slimm://x", deliver));
  }
  CHECK(!flooded.Offer("slimm://x", deliver));
}

void TestShortcutRepairDue() {
  CHECK(slimm::ShortcutRepairDue("0.136.0", ""));
  CHECK(slimm::ShortcutRepairDue("0.136.0", "0.135.0"));
  CHECK(!slimm::ShortcutRepairDue("0.136.0", "0.136.0"));
  CHECK(slimm::ShortcutRepairDue("", ""));
  CHECK(slimm::TrimLineEnding("0.136.0\r\n") == "0.136.0");
}

// WS_OVERLAPPEDWINDOW | WS_VISIBLE, and what the engine leaves of it in full screen.
constexpr uint32_t kPopOutWindow = 0x10CF0000;
constexpr uint32_t kPopOutFull = 0x100B0000;
const slimm::MonitorArea kSecondScreen{1920, 0, 4480, 1440};

void AFullScreenPopOutCannotBeSnapped() {
  CHECK(slimm::PopOutStyle(kPopOutWindow) == kPopOutWindow);
  CHECK((slimm::PopOutStyle(kPopOutFull) & slimm::kMaximizeBox) == 0);
}

void AFullScreenPopOutAlwaysHasAWholeScreen() {
  // Windows moves it off an unplugged screen with the size it had there.
  slimm::WindowStep moved{1920, 0, 1920, 1080, true, true};
  CHECK(slimm::HoldPopOutToMonitor(kPopOutFull, kSecondScreen, &moved));
  CHECK(moved.x == 1920 && moved.y == 0);
  CHECK(moved.width == 2560 && moved.height == 1440);
  CHECK(!slimm::HoldPopOutToMonitor(kPopOutFull, kSecondScreen, &moved));

  slimm::WindowStep only_moved{2000, 10, 0, 0, true, false};
  CHECK(slimm::HoldPopOutToMonitor(kPopOutFull, kSecondScreen, &only_moved));
  CHECK(only_moved.sizes && only_moved.width == 2560);
}

void AnyOtherPopOutMovesFreely() {
  slimm::WindowStep step{100, 100, 640, 360, true, true};
  CHECK(!slimm::HoldPopOutToMonitor(kPopOutWindow, kSecondScreen, &step));
  CHECK(step.x == 100 && step.width == 640);
  // Minimizing parks a window far outside every screen.
  slimm::WindowStep parked{-32000, -32000, 160, 28, true, true};
  CHECK(!slimm::HoldPopOutToMonitor(kPopOutFull | slimm::kMinimized,
                                    kSecondScreen, &parked));
  slimm::WindowStep order_only{0, 0, 0, 0, false, false};
  CHECK(!slimm::HoldPopOutToMonitor(kPopOutFull, kSecondScreen, &order_only));
}

void OnlyAMaximizedOverhangIsKeptOut() {
  CHECK(slimm::OverhangsMonitor({1912, -8, 4488, 1400}, kSecondScreen));
  CHECK(!slimm::OverhangsMonitor(kSecondScreen, kSecondScreen));
}

int main() {
  TestPendingLinks();
  TestShortcutRepairDue();
  ClipboardImagesPastTheServersPixelCapAreRefused();
  ATogglesShiftIsExact();
  AToggleNeedsEveryModifierItNames();
  AnExtraCtrlAltOrMetaBlocksABareKey();
  HoldToTalkIgnoresAHeldShiftButNotOtherModifiers();
  AnOptionalShiftStillNeedsShiftWhenTheChordNamesIt();
  AModifierKeyBoundOnItsOwnIsNotComparedWithItself();
  AModifierKeyStillRejectsADifferentHeldModifier();
  AKeyEventSurvivesPacking();
  ARetryStopsAtTheFirstSuccess();
  ARetryThatNeverSucceedsWaitsOneLessThanItTries();
  AFirstTrySuccessNeverWaits();
  ASingleAttemptNeverWaits();
  ALinkForwardsToACopyFromAnotherVersionFolder();
  OnlyASlimmArgumentIsALink();
  AnInstalledCopyRegistersItsLauncher();
  TheRunFolderRegistersItsLauncher();
  APinnedRunFolderCopyGoesThroughTheLauncher();
  APinBesideARunningCopyOnlyHandsFocusOver();
  TheHandOverNamesTheCopyTheLauncherWaitsFor();
  ACopyOutsideTheLayoutRegistersItself();
  TheOpenCommandMatchesTheSetup();
  ASecondPressSoonAndNearIsADoubleClick();
  AClearedPressNeverStartsADoubleClick();
  OnlyTheHostPageStaysInThePlayer();
  OnlyWebLinksReachTheBrowser();
  TheWebAppRectScalesBothEdges();
  ABadWebAppRectIsEmptyOrUnscaled();
  OnlyHttpAndHttpsLinksOpenInTheWebApp();
  OnlyTheOpenedLinkMayNavigate();
  EnteringFullScreenNeverPassesThroughTheOldSize();
  OnlyTheFullScreenMoveIsSized();
  AFullScreenPopOutCannotBeSnapped();
  AFullScreenPopOutAlwaysHasAWholeScreen();
  AnyOtherPopOutMovesFreely();
  OnlyAMaximizedOverhangIsKeptOut();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d check(s) failed\n", g_failures);
    return 1;
  }
  std::puts("runner logic ok");
  return 0;
}
