// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef RUNNER_CRASH_HANDLER_H_
#define RUNNER_CRASH_HANDLER_H_

/// Records the next unhandled exception or CRT abort as `last-crash.txt` and
/// `last-crash.dmp` under `%LOCALAPPDATA%\slim-m`, which the next launch reports
/// (previous_crash.dart). Call first thing in wWinMain.
void InstallCrashHandler();

#endif  // RUNNER_CRASH_HANDLER_H_
