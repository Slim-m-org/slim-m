// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import type { APIRequestContext } from '@playwright/test';
import type { FlutterApp } from '../flutter';
import { expect, signIn, step, test } from '../fixtures';
import { L } from '../labels';
import type { Stack } from '../stack';

const NOT_RECOGNISED = 'This Space does not recognise your sign-in right now';
const DRAFT = 'half a thought that nobody has sent';

/** Signs the newest other device of the user out, as its owner does from a second device. */
async function signOutNewestDevice(request: APIRequestContext, stack: Stack, username: string): Promise<void> {
  const login = await request.post(`${stack.api}/auth/login`, {
    data: { username, password: stack.secret, device_name: 'another device' },
  });
  expect(login.ok(), await login.text()).toBe(true);
  const headers = { authorization: `Bearer ${(await login.json()).access_token}` };
  const devices: { id: string; is_current: boolean; created_at: number }[] = await (
    await request.get(`${stack.api}/devices`, { headers })
  ).json();
  const [newest] = devices.filter((d) => !d.is_current).sort((a, b) => b.created_at - a.created_at);
  expect((await request.delete(`${stack.api}/devices/${newest.id}`, { headers })).ok()).toBe(true);
}

/** Flutter puts a field's text into its input only once the field has focus. */
async function seeValue(app: FlutterApp, label: string, value: string): Promise<void> {
  await expect(async () => {
    await app.field(label).focus();
    await app.flutterFrames();
    await expect(app.field(label)).toHaveValue(value, { timeout: 1_000 });
  }).toPass({ timeout: 30_000 });
}

test.describe('who may end a sign-in', () => {
  test('a login page answering for the server does not, and the server ending it says why', async ({ users, stack, playwright }) => {
    const { alice } = users;
    await signIn(alice, stack, 'alice');
    await alice.see(L.TEXT_CHANNEL);

    await step('a proxy answers every renewal with its own 401 page', async () => {
      await alice.page.route('**/auth/refresh', (route) =>
        route.fulfill({ status: 401, contentType: 'text/html', body: '<html>Please sign in</html>' }),
      );
      await alice.open(stack.web);
      await alice.see(NOT_RECOGNISED);
      await alice.see(L.TEXT_CHANNEL);
      expect(alice.page.url()).toContain('#/channels');
    });

    await step('the server is back, and alice is where she was', async () => {
      await alice.page.unroute('**/auth/refresh');
      await alice.seeNo(NOT_RECOGNISED, 90_000);
      await alice.see('Alice, online');
    });

    await step('she is signed out from another device and reads why, with her name filled in', async () => {
      await alice.click(L.TEXT_CHANNEL, { contains: true });
      await alice.type(L.COMPOSER, DRAFT);
      const request = await playwright.request.newContext({ ignoreHTTPSErrors: true });
      await signOutNewestDevice(request, stack, 'alice');
      await request.dispose();
      await alice.see('You were signed out because your password changed or this device was signed out');
      await seeValue(alice, L.USERNAME, 'alice');
    });

    await step('her draft is still there after signing in again', async () => {
      await alice.type(L.PASSWORD, stack.secret);
      await alice.click(L.SIGN_IN);
      await alice.waitForUrl('#/channels');
      await alice.click(L.TEXT_CHANNEL, { contains: true });
      await seeValue(alice, L.COMPOSER, DRAFT);
    });
  });
});
