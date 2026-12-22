// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import type { Page } from '@playwright/test';
import { FlutterApp } from '../flutter';
import { expect, signIn, step, test } from '../fixtures';
import { L } from '../labels';

/** The sign-in screen a Space already known to the app opens on. */
const SIGNED_OUT_SCREEN = 'Welcome back';

/** A second tab of the user's own browser, which shares the cookie session and the tab lock. */
async function openSecondTab(app: FlutterApp, web: string): Promise<FlutterApp> {
  const second = new FlutterApp(await app.page.context().newPage(), `${app.name}-second-tab`);
  await second.open(web);
  return second;
}

/** Tabs that cannot tell each other about a renewal, so only the shared lock and storage keep them from rotating one cookie twice. */
const DEAF_BROADCAST_CHANNEL = `window.BroadcastChannel = class {
  postMessage() {}
  addEventListener() {}
  removeEventListener() {}
  close() {}
};`;

/** How long a renewal waits for the other tab's, which a tab holding the shared lock never sends. */
const RENEWAL_MEETING_MS = 1_500;

/** Sends the tabs' first renewals out at the same instant, as two tabs whose access tokens lapse together do. */
function renewalsTogether(tabCount: number): () => Promise<void> {
  let arrived = 0;
  let meet!: () => void;
  const met = new Promise<void>((resolve) => (meet = resolve));
  return async () => {
    if (++arrived >= tabCount) meet();
    await Promise.race([met, new Promise((resolve) => setTimeout(resolve, RENEWAL_MEETING_MS))]);
  };
}

/** Answers the page's next authenticated call with 401, which is what an access token that just lapsed looks like. */
async function expireAccessToken(page: Page, beforeRenewal: () => Promise<void>): Promise<() => boolean> {
  let spent = false;
  await page.route('**/*', async (route) => {
    const request = route.request();
    if (request.url().includes('/auth/refresh') && request.method() === 'POST') await beforeRenewal();
    const authenticated = 'authorization' in (await request.allHeaders());
    if (!spent && authenticated && !request.url().includes('/auth/')) {
      spent = true;
      await route.fulfill({ status: 401, contentType: 'application/json', body: '{"error":"unauthorized"}' });
      return;
    }
    await route.continue();
  });
  return () => spent;
}

interface Renewal {
  status: number;
  cookie: string | undefined;
}

/** Every answer to a token renewal on the page, with the cookie that renewal spent. */
function watchRenewals(page: Page): Renewal[] {
  const renewals: Renewal[] = [];
  page.on('response', async (response) => {
    if (!response.url().includes('/auth/refresh')) return;
    renewals.push({ status: response.status(), cookie: (await response.request().allHeaders()).cookie });
  });
  return renewals;
}

async function openAccountPane(app: FlutterApp): Promise<void> {
  await app.click(L.PERSONAL_SETTINGS);
  await app.click(L.ACCOUNT_PANE);
}

test.describe('two tabs of one account', () => {
  test('both renew at the same moment, one after the other, and neither is signed out', async ({ signedIn, stack }) => {
    const first = signedIn.alice;
    await first.page.context().addInitScript(DEAF_BROADCAST_CHANNEL);
    await first.open(stack.web);
    const second = await openSecondTab(first, stack.web);
    await Promise.all([first.see(L.TEXT_CHANNEL), second.see(L.TEXT_CHANNEL)]);
    const renewals = [watchRenewals(first.page), watchRenewals(second.page)];
    const together = renewalsTogether(2);
    const spent = [await expireAccessToken(first.page, together), await expireAccessToken(second.page, together)];

    await step('both tabs ask the server something with an access token that has lapsed', async () => {
      await Promise.all([openAccountPane(first), openAccountPane(second)]);
      await expect.poll(() => spent.every((has) => has()), { message: 'each tab sent a call that was answered 401' }).toBe(true);
    });

    await step('the server never read one cookie spent twice as theft', async () => {
      await expect.poll(() => renewals.flat().length, { message: 'each tab renewed once', timeout: 20_000 }).toBe(2);
      const spent = renewals.flat();
      expect(spent.map((r) => r.status), 'a renewal was refused').toEqual([200, 200]);
      expect(new Set(spent.map((r) => r.cookie)).size, 'both tabs spent the same cookie').toBe(2);
    });

    await step('both tabs are still signed in', async () => {
      for (const tab of [first, second]) {
        await tab.click(L.BACK_TO_CHANNELS);
        await tab.see(L.TEXT_CHANNEL);
        expect(tab.page.url()).toContain('#/channels');
      }
    });
    await second.page.close();
  });

  test('signing out in one tab signs the other tab out', async ({ users, stack }) => {
    const first = users.alice;
    await step('alice signs in on her own device session, so the other specs keep theirs', async () => {
      await signIn(first, stack, 'alice');
    });
    const second = await openSecondTab(first, stack.web);
    await second.see(L.TEXT_CHANNEL);

    await step('she signs out in the first tab', async () => {
      await openAccountPane(first);
      await first.click(L.SIGN_OUT);
      await first.see(SIGNED_OUT_SCREEN);
    });

    await step('the second tab says why it is signed out, without being touched', async () => {
      await second.see('You were signed out in another tab');
      expect(second.page.url()).not.toContain('#/channels');
    });
  });
});
