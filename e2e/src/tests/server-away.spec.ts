// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { inCall } from '../call';
import { test, step } from '../fixtures';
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
      await alice.page.screenshot({ path: test.info().outputPath('away.png') });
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
