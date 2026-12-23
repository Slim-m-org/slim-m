// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import type { BrowserContext, Page } from '@playwright/test';
import { carryOverSession, expect, signIn, step, test } from '../fixtures';
import { FlutterApp } from '../flutter';
import { L } from '../labels';
import { openChannel, uniqueText } from '../messages';
import { readRawStack, type Stack } from '../stack';

const OTHER_CHANNEL = 'second-room';

/** Serves the bundle as another build from now on, which is all a deploy changes for the browser. */
async function deploy(page: Page, stack: Stack, build: string): Promise<void> {
  const answer = await page.request.get(`${stack.web}/__e2e/build/${build}`);
  expect(answer.status(), 'the bundle must be built with its e2e build id').toBe(204);
}

async function openTab(context: BrowserContext, name: string, url: string): Promise<FlutterApp> {
  const app = new FlutterApp(await context.newPage(), name);
  await app.open(url);
  await app.see(L.TEXT_CHANNEL);
  return app;
}

/** Opens [channel] and expects its draft; Flutter fills the real input only while it has focus. */
async function expectDraft(app: FlutterApp, channel: string, draft: string): Promise<void> {
  await openChannel(app, channel);
  await expect(async () => {
    await app.field(L.COMPOSER).focus();
    await app.flutterFrames();
    await expect(app.field(L.COMPOSER)).toHaveValue(draft, { timeout: 1_000 });
  }, `${app.name} should have the draft of ${channel}`).toPass({ timeout: 20_000 });
}

/** Leaves [draft] unsent in [channel], in place of whatever an earlier test left there. */
async function writeDraft(app: FlutterApp, channel: string, draft: string): Promise<void> {
  await openChannel(app, channel);
  await app.field(L.COMPOSER).focus();
  await app.replaceFocusedText(draft);
  // A draft is written behind the keystroke, so the tab stays open for a moment as a person's would.
  await app.page.waitForTimeout(1_000);
}

/** A second text channel, so two tabs can each keep a draft of their own. */
async function createOtherChannel(): Promise<void> {
  const { api, secret } = readRawStack();
  const post = async (path: string, body: object, token?: string) => {
    const answer = await fetch(`${api}${path}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', ...(token && { Authorization: `Bearer ${token}` }) },
      body: JSON.stringify(body),
    });
    if (!answer.ok) throw new Error(`${path} failed: ${answer.status}`);
    return answer.json() as Promise<{ access_token: string }>;
  };
  const { access_token: token } = await post('/auth/login', { username: 'alice', password: secret, device_name: 'e2e-channel' });
  await post('/channels', { name: OTHER_CHANNEL, kind: 'text' }, token);
}

/** Which of [needles] are in any file the origin keeps in IndexedDB or OPFS. */
async function storedAmong(page: Page, needles: string[]): Promise<string[]> {
  return page.evaluate(async (wanted) => {
    const found = new Set<string>();
    const scan = (content: ArrayBuffer | Uint8Array | string) => {
      const text = typeof content === 'string' ? content : new TextDecoder().decode(content);
      for (const needle of wanted) if (text.includes(needle)) found.add(needle);
    };
    const settled = <T>(request: IDBRequest<T>) =>
      new Promise<T>((resolve, reject) => {
        request.onsuccess = () => resolve(request.result);
        request.onerror = () => reject(request.error);
      });
    const bytes = async (value: unknown) => {
      if (value instanceof Blob) return new Uint8Array(await value.arrayBuffer());
      if (value instanceof ArrayBuffer) return new Uint8Array(value);
      return new TextEncoder().encode(JSON.stringify(value));
    };
    for (const { name } of await indexedDB.databases()) {
      const db = await settled(indexedDB.open(name!));
      for (const store of db.objectStoreNames) {
        const of = db.transaction(store).objectStore(store);
        const [keys, values] = await Promise.all([settled(of.getAllKeys()), settled(of.getAll())]);
        // A file is kept in blocks keyed by file and offset, so a value may lie across two of them.
        const files = new Map<unknown, number[]>();
        for (const [at, value] of values.entries()) {
          const content = await bytes(value);
          if (store !== 'blocks') scan(content);
          else {
            const [file] = keys[at] as [number, number];
            const whole = files.get(file) ?? [];
            for (const byte of content) whole.push(byte);
            files.set(file, whole);
          }
        }
        for (const whole of files.values()) scan(new Uint8Array(whole));
      }
      db.close();
    }
    const walk = async (directory: FileSystemDirectoryHandle) => {
      for await (const entry of directory.values()) {
        if (entry.kind === 'directory') await walk(entry as FileSystemDirectoryHandle);
        else scan(await (await (entry as FileSystemFileHandle).getFile()).arrayBuffer());
      }
    };
    await walk(await navigator.storage.getDirectory());
    return wanted.filter((needle) => found.has(needle));
  }, needles);
}

interface Fill {
  from: number;
  to: number;
  byte: number;
}

/** What a browser killed mid-write can leave of a page. */
const GARBAGE: Fill = { from: 0, to: 4096, byte: 0xab };

/** Overwrites the bytes [fill] names in every page of the closed database that holds [text]; says how many. */
async function overwritePagesWith(page: Page, text: string, fill: Fill): Promise<number> {
  return page.evaluate(async ({ needle, from, to, byte }) => {
    const bytes = new TextEncoder().encode(needle);
    const holds = (at: Uint8Array) => at.some((_, i) => bytes.every((byte, j) => at[i + j] === byte));
    const filled = (at: Uint8Array) => new Uint8Array(at).fill(byte, from, to);
    const settled = <T>(request: IDBRequest<T>) =>
      new Promise<T>((resolve, reject) => {
        request.onsuccess = () => resolve(request.result);
        request.onerror = () => reject(request.error);
      });
    let written = 0;
    for (const { name } of await indexedDB.databases()) {
      const db = await settled(indexedDB.open(name!));
      if (db.objectStoreNames.contains('blocks')) {
        const blocks = db.transaction('blocks', 'readwrite').objectStore('blocks');
        for (const key of await settled(blocks.getAllKeys())) {
          const block = new Uint8Array(await settled(blocks.get(key)));
          if (!holds(block)) continue;
          await settled(blocks.put(filled(block).buffer, key));
          written++;
        }
      }
      db.close();
    }
    const root = await navigator.storage.getDirectory();
    const stored = await root.getDirectoryHandle('drift_db').catch(() => undefined);
    if (!stored) return written;
    for await (const directory of stored.values()) {
      const file = await (directory as FileSystemDirectoryHandle).getFileHandle('database');
      const content = new Uint8Array(await (await file.getFile()).arrayBuffer());
      const writer = await file.createWritable({ keepExistingData: true });
      for (let at = 0; at < content.length; at += 4096) {
        const block = content.subarray(at, at + 4096);
        if (!holds(block)) continue;
        await writer.write({ type: 'write', position: at, data: filled(block) });
        written++;
      }
      await writer.close();
    }
    return written;
  }, { needle: text, ...fill });
}

test.describe('the local database of one browser', () => {
  let context: BrowserContext;

  test.beforeAll(createOtherChannel);

  test.beforeEach(async ({ browser, sessions }) => {
    context = await browser.newContext({ ignoreHTTPSErrors: true, storageState: sessions.alice });
  });

  test.afterEach(async ({ sessions }) => {
    const [page] = context.pages();
    if (page) await carryOverSession(new FlutterApp(page, 'alice'), sessions);
    await context.close();
  });

  test('two tabs from two builds both keep what they wrote', async ({ stack }) => {
    const older = uniqueText('kept by the older tab');
    const newer = uniqueText('kept by the newer tab');
    const control = await context.newPage();

    await deploy(control, stack, 'build-one');
    const first = await openTab(context, 'first tab', stack.web);
    await deploy(control, stack, 'build-two');
    const second = await openTab(context, 'second tab', stack.web);

    await step('each tab leaves a draft in a channel of its own', async () => {
      await writeDraft(first, L.TEXT_CHANNEL, 'a first try');
      await writeDraft(second, OTHER_CHANNEL, newer);
      await writeDraft(first, L.TEXT_CHANNEL, older);
    });
    await first.page.close();
    await second.page.close();

    await step('a new tab has both drafts', async () => {
      const later = await openTab(context, 'later tab', stack.web);
      await expectDraft(later, L.TEXT_CHANNEL, older);
      await expectDraft(later, OTHER_CHANNEL, newer);
    });
  });

  test('a tab that lost the worker download still shares with the next one', async ({ stack }) => {
    const older = uniqueText('kept by the tab that lost a request');
    const newer = uniqueText('kept by the tab after it');
    const control = await context.newPage();
    // The page downloads the file before the worker starts, so the refusal reaches the page and it asks again.
    expect((await control.request.get(`${stack.web}/__e2e/lose/drift_worker.js/1`)).status()).toBe(204);

    const first = await openTab(context, 'first tab', stack.web);
    const second = await openTab(context, 'second tab', stack.web);
    await step('each tab leaves a draft in a channel of its own', async () => {
      await writeDraft(first, L.TEXT_CHANNEL, older);
      await writeDraft(second, OTHER_CHANNEL, newer);
    });
    await first.page.close();
    await second.page.close();

    await step('a new tab has both drafts', async () => {
      const later = await openTab(context, 'later tab', stack.web);
      await expectDraft(later, L.TEXT_CHANNEL, older);
      await expectDraft(later, OTHER_CHANNEL, newer);
    });
  });

  test('a database whose creation was cut off is finished by the next tab', async ({ stack }) => {
    const draft = uniqueText('stored before the version was');
    const blank = await context.newPage();
    await blank.goto(`${stack.web}/version.json`);
    await step('alice leaves a draft and closes the app', async () => {
      const app = await openTab(context, 'first tab', stack.web);
      await writeDraft(app, L.TEXT_CHANNEL, draft);
      await app.page.close();
    });
    // The version is stored last, so a tab closed too early leaves every table and version 0.
    await expect(async () => {
      expect(await overwritePagesWith(blank, 'SQLite format 3', { from: 60, to: 64, byte: 0 })).toBeGreaterThan(0);
    }).toPass({ timeout: 10_000 });

    const app = await openTab(context, 'next tab', stack.web);
    await expectDraft(app, L.TEXT_CHANNEL, draft);
  });

  test('a tab from an older build has to go before the database opens', async ({ stack }) => {
    const draft = uniqueText('written before the update');
    const older = await context.newPage();
    await step('the browser has a draft', async () => {
      const app = await openTab(context, 'first tab', stack.web);
      await writeDraft(app, L.TEXT_CHANNEL, draft);
      await app.page.close();
    });
    await older.goto(`${stack.web}/version.json`);
    // All a tab from before the database claims says about itself.
    await older.evaluate(() => {
      const forever = new Promise(() => {});
      return new Promise<void>((held) => {
        void navigator.locks.request('slimm-tab-open', { mode: 'shared' }, () => (held(), forever));
      });
    });

    const app = new FlutterApp(await context.newPage(), 'new tab');
    await step('the new tab says which tab is in the way', async () => {
      await app.open(stack.web);
      await app.see('Another slim-m tab is using the saved channels');
    });
    await older.close();
    await step('Retry opens the database, with the draft still in it', async () => {
      await app.click('Retry');
      await app.see(L.VOICE_CHANNEL);
      await expectDraft(app, L.TEXT_CHANNEL, draft);
    });
  });

  test('a damaged database is replaced, and the draft in it is kept', async ({ stack }) => {
    const draft = uniqueText('older than the damage');
    const blank = await context.newPage();
    await blank.goto(`${stack.web}/version.json`);
    await step('alice leaves a draft and closes the app', async () => {
      const app = await openTab(context, 'first tab', stack.web);
      await writeDraft(app, L.TEXT_CHANNEL, draft);
      await app.page.close();
    });
    // Only the channel list holds this name, so the pages with the draft stay sound.
    await expect(async () => {
      expect(await overwritePagesWith(blank, L.VOICE_CHANNEL, GARBAGE)).toBeGreaterThan(0);
    }).toPass({ timeout: 10_000 });

    const app = await openTab(context, 'later tab', stack.web);
    await app.see('Your drafts and unsent messages were kept');
    await expectDraft(app, L.TEXT_CHANNEL, draft);
    await step('the fresh database opens without another word', async () => {
      await app.page.close();
      const again = await openTab(context, 'last tab', stack.web);
      await expectDraft(again, L.TEXT_CHANNEL, draft);
      await again.seeNo('Your drafts and unsent messages were kept', 1_000);
    });
  });
});

test('a sign-out leaves nothing of one person for the next on the same browser', async ({ browser, stack }) => {
  const context = await browser.newContext({ ignoreHTTPSErrors: true });
  const draft = uniqueText('left before the sign-out');
  const names = [L.TEXT_CHANNEL, L.VOICE_CHANNEL];
  const blank = await context.newPage();
  await blank.goto(`${stack.web}/version.json`);

  await step('alice signs in, leaves a draft and signs out, and the tab closes', async () => {
    const app = new FlutterApp(await context.newPage(), 'alice');
    await app.open(stack.web);
    await signIn(app, stack, 'alice');
    await writeDraft(app, L.TEXT_CHANNEL, draft);
    // Proves the search below can see what the app stores.
    await expect.poll(() => storedAmong(blank, names)).toEqual(names);
    await app.click(L.PERSONAL_SETTINGS);
    await app.click(L.ACCOUNT_PANE);
    await app.click(L.SIGN_OUT);
    await app.see('Welcome back');
    // Nothing on screen says the database has been cleared; a person takes at least this long to leave.
    await app.page.waitForTimeout(2_000);
    await app.page.close();
  });

  expect(await storedAmong(blank, [draft, ...names]), 'still in the browser after the sign-out').toEqual([]);

  await step('bob signs in on the same browser and finds an empty message box', async () => {
    const app = new FlutterApp(await context.newPage(), 'bob');
    await app.open(stack.web);
    await app.type('Username', 'bob');
    await app.type('Password', stack.secret);
    await app.click('Sign in');
    await app.waitForUrl('#/channels');
    const skip = await app.control(L.SKIP_SETUP, { timeout: 10_000 }).catch(() => undefined);
    if (skip) await skip.evaluate((el) => (el as HTMLElement).click());
    await openChannel(app, L.TEXT_CHANNEL);
    await app.field(L.COMPOSER).focus();
    // A restored draft arrives after the box does, and an empty box cannot be waited for.
    await app.page.waitForTimeout(1_000);
    await expect(app.field(L.COMPOSER)).toHaveValue('');
  });

  await context.close();
});
