// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import type { FlutterApp } from '../flutter';
import { inCall } from '../call';
import { expect, test, step } from '../fixtures';
import { L } from '../labels';
import { repoRoot, workDir } from '../stack';

const AWAY = "The server can't be reached. You'll join when it's back.";

function stopServer(): void {
  process.kill(Number(readFileSync(path.join(workDir(), 'pids', 'api.pid'), 'utf8')), 'SIGTERM');
}

function startServer(): void {
  execFileSync('bash', [path.join(repoRoot, 'scripts', 'e2e-stack.sh'), 'restart-server'], {
    stdio: 'inherit',
    env: { ...process.env, E2E_WORK: workDir() },
  });
}

/** The page as a phone and as a computer show it, kept with the test's results. */
async function picture(app: FlutterApp, name: string): Promise<void> {
  const wide = app.page.viewportSize();
  await app.page.screenshot({ path: test.info().outputPath(`${name}-desktop.png`) });
  await app.page.setViewportSize({ width: 390, height: 844 });
  await app.see('Try again');
  await app.painted();
  await app.page.screenshot({ path: test.info().outputPath(`${name}-phone.png`) });
  if (wide) await app.page.setViewportSize(wide);
  await app.see('Try again');
}

test('a join while the server is away is made once it is back', async ({ signedIn }) => {
  const { alice } = signedIn;
  let isAway = false;
  try {
    await step('the server stops, and alice clicks the voice channel', async () => {
      stopServer();
      isAway = true;
      await alice.click(L.VOICE_CHANNEL);
    });
    await step('she reads why nothing happens, and may try again herself', async () => {
      await alice.see(AWAY);
      await alice.see('Try again');
      await alice.see('Cancel');
      await picture(alice, 'away');
    });
    await step('the server comes back, and she is in the call without a click', async () => {
      startServer();
      isAway = false;
      await inCall(alice, 'Alice');
      await alice.page.screenshot({ path: test.info().outputPath('back.png') });
    });
  } finally {
    if (isAway) startServer();
  }
  await alice.click(L.LEAVE_CALL);
});

test('Cancel ends the wait, and the server coming back opens no call', async ({ signedIn }) => {
  const { alice } = signedIn;
  let isAway = false;
  try {
    await step('the server stops, and alice clicks the voice channel', async () => {
      stopServer();
      isAway = true;
      await alice.click(L.VOICE_CHANNEL);
      await alice.see(AWAY);
      await picture(alice, 'after-a-call');
    });
    await step('she cancels, and may join as before', async () => {
      await alice.click('Cancel');
      await alice.seeNo(AWAY);
      await alice.see('Join the call muted', 30_000);
    });
    await step('the server comes back, and she is still in no call', async () => {
      startServer();
      isAway = false;
      await alice.page.waitForTimeout(20_000);
      await expect(alice.exact(L.LEAVE_CALL)).toHaveCount(0);
    });
  } finally {
    if (isAway) startServer();
  }
});
