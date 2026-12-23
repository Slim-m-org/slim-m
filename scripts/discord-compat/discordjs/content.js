// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/** What an ordinary discord.js bot does with webhooks and with the files of its messages. */
const { AttachmentBuilder, Client, Events, GatewayIntentBits, WebhookClient, version } = require('discord.js');

const say = (step, value = true) => console.log(JSON.stringify({ step, value }));
const failed = (where) => (error) => say('error', `${where}: ${error?.stack ?? error}`);
process.on('unhandledRejection', failed('unhandled'));

const rest = { api: `${process.env.API}/api` };
const client = new Client({
  rest,
  intents: [GatewayIntentBits.Guilds, GatewayIntentBits.GuildWebhooks, GatewayIntentBits.GuildMessages,
    GatewayIntentBits.MessageContent],
});
const file = (name, text) => new AttachmentBuilder(Buffer.from(text), { name });
const names = (message) => [...message.attachments.values()].map((one) => one.name);

async function webhooks(guild, channel) {
  const made = await channel.createWebhook({ name: 'Bridge', reason: 'check' });
  const post = await made.send({ content: 'from far', username: 'Mia', avatarURL: 'https://example.org/a.png',
    files: [file('note.txt', 'note')] });
  say('post', { name: post.author.username, webhook: post.webhookId === made.id, files: names(post) });
  const changed = await made.editMessage(post, { content: 'from very far' });
  const read = await made.fetchMessage(post.id);
  say('edited', [changed.content, read.content]);
  const short = await made.send('gone soon');
  await made.deleteMessage(short);
  await new WebhookClient({ id: made.id, token: made.token }, { rest }).send('by its token');
  await made.edit({ name: 'Bridge two' });
  const listed = [await channel.fetchWebhooks(), await guild.fetchWebhooks()];
  say('listed', listed.map((all) => all.map((one) => [one.name, Boolean(one.token)])));
  const second = await channel.createWebhook({ name: 'Short' });
  await second.delete();
  await made.delete();
  say('left', (await channel.fetchWebhooks()).size);
}

async function files(channel) {
  const sent = await channel.send({ content: 'files', files: [file('a.txt', 'a'), file('b.txt', 'b')] });
  const stay = (message) => [...message.attachments.values()];
  const more = await sent.edit({ attachments: stay(sent), files: [file('c.txt', 'c')] });
  const kept = await more.edit({ attachments: stay(more).slice(1) });
  const swapped = await kept.edit({ attachments: [], files: [file('d.txt', 'd')] });
  say('files', [more, kept, swapped].map(names));
  const linked = await channel.send('see https://example.org');
  say('hidden', (await linked.suppressEmbeds()).flags.has('SuppressEmbeds'));
}

client.once(Events.ClientReady, async () => {
  const guild = client.guilds.cache.first();
  const channel = guild.channels.cache.find((one) => one.name === 'general');
  say('version', version);
  await webhooks(guild, channel).catch(failed('webhooks'));
  await files(channel).catch(failed('files'));
  say('done');
});
let updates = 0;
client.on(Events.WebhooksUpdate, () => say('webhook events', (updates += 1)));
client.on(Events.Error, failed('client'));
client.login(process.env.TOKEN).catch(failed('login'));
