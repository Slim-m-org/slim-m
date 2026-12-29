// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import { expect, test, step } from '../fixtures';
import { join } from '../call';
import type { FlutterApp } from '../flutter';
import { L } from '../labels';

/** Reads the order as this user sees it, then closes the list again. */
async function seesOrder(app: FlutterApp, first: string, second: string): Promise<void> {
  await app.click(L.HAND_ORDER, { contains: true });
  await expect(app.text(`1, ${first}`).first()).toBeAttached();
  await expect(app.text(`2, ${second}`).first()).toBeAttached();
  await app.page.keyboard.press('Escape');
  await expect(app.text(`1, ${first}`)).toHaveCount(0);
}

test('raised hands keep one order for everybody and go down together', async ({ signedIn }) => {
  const { alice, bob } = signedIn;

  await step('bob joins alone, mutes and raises a hand', async () => {
    await join(bob, L.VOICE_CHANNEL, 'Bob');
    await bob.click(L.MUTE);
    await bob.click(L.RAISE_HAND);
    await expect(bob.exact(L.ONE_HAND_UP)).toBeAttached();
  });
  await step('alice joins later and finds it up', async () => {
    await join(alice, L.VOICE_CHANNEL, 'Alice');
    await expect(alice.exact(L.ONE_HAND_UP)).toBeAttached();
    await alice.click(L.MUTE);
  });
  await step('alice raises one too, and both see bob first', async () => {
    await alice.click(L.RAISE_HAND);
    await seesOrder(alice, 'Bob', 'Alice (you)');
    await seesOrder(bob, 'Bob (you)', 'Alice');
  });
  await step('bob lowers and raises again, which is the end of the queue', async () => {
    await bob.click(L.LOWER_HAND);
    await expect(alice.exact(L.ONE_HAND_UP)).toBeAttached();
    await bob.click(L.RAISE_HAND);
    await seesOrder(alice, 'Alice (you)', 'Bob');
    await seesOrder(bob, 'Alice', 'Bob (you)');
  });
  await step('alice may silence others, so all of them go down', async () => {
    await alice.click(L.HAND_ORDER, { contains: true });
    await alice.click(L.LOWER_ALL_HANDS);
    await expect(alice.control(L.RAISE_HAND)).resolves.toBeTruthy();
    await expect(bob.control(L.RAISE_HAND)).resolves.toBeTruthy();
  });
  await step('leaving takes the hand along', async () => {
    await bob.click(L.RAISE_HAND);
    await expect(alice.exact(L.ONE_HAND_UP)).toBeAttached();
    await bob.click(L.LEAVE_CALL);
    await expect(alice.exact(L.ONE_HAND_UP)).toHaveCount(0);
    await alice.click(L.LEAVE_CALL);
  });
});
