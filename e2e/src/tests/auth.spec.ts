// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import { expect, signIn, test, step } from '../fixtures';
import type { FlutterApp } from '../flutter';

test.describe('signing in', () => {
  test('alice and bob each sign in with their own account', async ({ users, stack }) => {
    for (const [name, app] of Object.entries(users)) {
      await step(`${name} signs in through the Space connect flow`, async () => {
        await signIn(app, stack, name as 'alice' | 'bob');
      });
      await step(`${name} lands on the channel list with the seeded channels`, async () => {
        await app.see('general');
        await app.see('lounge');
        await app.see(`${name}, online`);
      });
      expect(app.page.url()).toContain('#/channels');
    }
  });

  // The database worker downloads SQLite itself, and playwright cannot intercept a shared worker's requests.
  const reopenLosing = async (app: FlutterApp, web: string, times: number) => {
    await app.page.goto('about:blank');
    await loseSqlite(app, web, times);
    await app.open(web);
  };
  const loseSqlite = (app: FlutterApp, web: string, times: number) =>
    app.page.request.get(`${web}/__e2e/lose/sqlite3.wasm/${times}`);

  // Every spec shares one stack, so a test that failed half way must not leave the file refused.
  test.afterEach(async ({ request, stack }) => {
    await request.get(`${stack.web}/__e2e/lose/sqlite3.wasm/0`);
  });

  test('a lost download of the local database recovers without a click', async ({ users, stack }) => {
    const { alice } = users;
    await signIn(alice, stack, 'alice');
    await step('alice reopens the app and the download fails once', async () => {
      await reopenLosing(alice, stack.web, 1);
      await alice.see('general');
    });
    const next = await alice.page.request.get(`${stack.web}/sqlite3.wasm`);
    expect(next.status(), 'the app never asked for the file that was meant to be lost').toBe(200);
  });

  test('a local database that never loads says why, and Retry brings the channels back', async ({ users, stack }) => {
    const { alice } = users;
    await signIn(alice, stack, 'alice');
    await step('alice reopens the app and every download fails', async () => {
      await reopenLosing(alice, stack.web, 99);
      await alice.see('could not be opened');
      await alice.see('HTTP status code is not ok');
    });
    await step('the download works again and alice presses Retry', async () => {
      await loseSqlite(alice, stack.web, 0);
      await alice.click('Retry');
      await alice.see('general');
    });
  });
});
