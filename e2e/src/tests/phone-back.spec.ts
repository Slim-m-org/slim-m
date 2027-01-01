// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import { expect, step, test } from '../fixtures';
import type { FlutterApp } from '../flutter';
import { L } from '../labels';
import { expectSent, openChannel, send, settledBox, uniqueText } from '../messages';

const PHONE = { width: 360, height: 780 };

/** A press on the message's own line, held long enough to read as a long press. */
async function longPress(app: FlutterApp, text: string): Promise<void> {
  const box = await settledBox(app, app.text(text).last());
  await app.page.mouse.move(box.x + box.width / 3, box.y + box.height - 12);
  await app.page.mouse.down();
  await app.page.waitForTimeout(900);
  await app.page.mouse.up();
}

/** Waits out the relayout, since a click on a row of the wide layout that is going away is lost. */
async function asPhone(app: FlutterApp): Promise<void> {
  await app.page.setViewportSize(PHONE);
  await app.seeNo('MEMBERS · ');
  await app.flutterFrames(6);
}

/** What the phone's back gesture does in a mobile browser. */
async function back(app: FlutterApp): Promise<void> {
  await app.page.evaluate(() => window.history.back());
}

// Browser back arrives as route information, which only the web build turns into "close the sheet".
test.describe('browser back on a phone', () => {
  test('closes a sheet on the channel list and leaves the list in place', async ({ signedIn }) => {
    const { alice } = signedIn;
    await asPhone(alice);
    // A history entry behind the list, so that a back which misses the sheet has a page to change.
    await openChannel(alice, L.TEXT_CHANNEL);
    await alice.click(L.BACK_TO_CHANNELS);
    await alice.see(L.NEW_GROUP_MESSAGE);
    const list = alice.page.url();

    await step('alice opens the new group message sheet', async () => {
      await alice.click(L.NEW_GROUP_MESSAGE);
      await alice.seeField(L.SEARCH_PEOPLE);
    });

    await step('back closes the sheet and changes no page', async () => {
      await back(alice);
      await expect(alice.field(L.SEARCH_PEOPLE)).toHaveCount(0);
      await expect.poll(() => alice.page.url()).toBe(list);
    });
  });

  test('closes the message actions and stays in the conversation', async ({ signedIn }) => {
    const { alice } = signedIn;
    await asPhone(alice);
    const text = uniqueText('press me');
    await openChannel(alice, L.TEXT_CHANNEL);
    await send(alice, text);
    await expectSent(alice, text);
    const conversation = alice.page.url();

    await step('a long press opens the message actions', async () => {
      await longPress(alice, text);
      await expect(alice.exact('Reply')).toBeAttached();
    });

    await step('back closes them and the conversation stays', async () => {
      await back(alice);
      // Quotes and thread counts in the channel contain the word too, so only the action's whole name counts.
      await expect(alice.exact('Reply')).toHaveCount(0);
      await alice.see(text);
      await expect.poll(() => alice.page.url()).toBe(conversation);
    });

    await step('the next back leaves the conversation', async () => {
      await back(alice);
      await expect.poll(() => alice.page.url()).not.toBe(conversation);
    });
  });
});
