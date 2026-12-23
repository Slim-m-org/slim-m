// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/** What an ordinary discord.js bot does with webhooks, the files of its messages, emoji, polls and sounds. */
const { AttachmentBuilder, Client, Events, GatewayIntentBits, WebhookClient, version } = require('discord.js');

const say = (step, value = true) => console.log(JSON.stringify({ step, value }));
const failed = (where) => (error) => say('error', `${where}: ${error?.stack ?? error}`);
process.on('unhandledRejection', failed('unhandled'));

const rest = { api: `${process.env.API}/api` };
const client = new Client({
  rest,
  intents: [GatewayIntentBits.Guilds, GatewayIntentBits.GuildWebhooks, GatewayIntentBits.GuildExpressions, GatewayIntentBits.GuildMessages,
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

const PIXEL = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

async function emoji(guild, channel) {
  const made = await guild.emojis.create({ attachment: Buffer.from(PIXEL, 'base64'), name: 'blob' });
  const sent = await channel.send(`emoji ${made}`);
  // Compared now: the library changes this same object when the message is read again.
  const carried = sent.content === `emoji <:blob:${made.id}>`;
  await sent.react(made);
  const renamed = await made.edit({ name: 'drop' });
  const read = await channel.messages.fetch({ message: sent.id, force: true });
  say('emoji', [carried, renamed.name, read.reactions.cache.first().emoji.name]);
  await made.delete();
  say('emoji left', (await guild.emojis.fetch()).size);
  const own = await client.application.emojis.create({ attachment: Buffer.from(PIXEL, 'base64'), name: 'own' });
  const listed = await client.application.emojis.fetch();
  await own.delete();
  say('own emoji', listed.map((one) => one.name));
}

async function poll(channel) {
  const answers = [{ text: 'Pizza', emoji: '\u{1F355}' }, { text: 'Soup' }];
  const sent = await channel.send({ poll: { question: { text: 'Lunch?' }, answers, duration: 2, allowMultiselect: false } });
  say('poll', [sent.poll.question.text, ...sent.poll.answers.map((one) => `${one.emoji?.name ?? ''}${one.text}`)]);
  const refused = await sent.poll.answers.first().fetchVoters().catch((error) => error.code);
  const ended = await sent.poll.end();
  say('poll ended', [refused, ended.poll.resultsFinalized]);
}

// Ten silent frames of 128 kbit/s at 44.1 kHz.
const MP3 = Buffer.concat(Array.from({ length: 10 }, () => Buffer.concat([Buffer.from([0xff, 0xfb, 0x90, 0x00]), Buffer.alloc(413)])));

async function sounds(guild) {
  // The server starts with some of its own.
  const count = async () => (await guild.soundboardSounds.fetch(undefined, { cache: false })).size;
  const before = await count();
  const made = await guild.soundboardSounds.create({ name: 'Horn', file: MP3, contentType: 'audio/mpeg' });
  const first = made.name;
  const renamed = await made.edit({ name: 'Trumpet' });
  const more = await count();
  await made.delete();
  say('sound', [first, renamed.name, more - before, (await count()) - before]);
}

async function stickers(guild) {
  const refused = await guild.stickers.create({ file: file('wave.png', 'wave'), name: 'wave', tags: 'wave' }).catch((error) => error.code);
  say('stickers', [(await guild.stickers.fetch()).size, refused]);
}

client.once(Events.ClientReady, async () => {
  const guild = client.guilds.cache.first();
  const channel = guild.channels.cache.find((one) => one.name === 'general');
  say('version', version);
  await webhooks(guild, channel).catch(failed('webhooks'));
  await files(channel).catch(failed('files'));
  await emoji(guild, channel).catch(failed('emoji'));
  await poll(channel).catch(failed('poll'));
  await sounds(guild).catch(failed('sounds'));
  await stickers(guild).catch(failed('stickers'));
  say('done');
});
let updates = 0;
client.on(Events.WebhooksUpdate, () => {
  updates += 1;
  say('webhook events', updates);
});
const told = { [Events.GuildEmojiCreate]: 'added', [Events.GuildEmojiUpdate]: 'renamed', [Events.GuildEmojiDelete]: 'removed' };
for (const [event, what] of Object.entries(told)) client.on(event, () => say(`emoji ${what}`));
client.on(Events.Error, failed('client'));
client.login(process.env.TOKEN).catch(failed('login'));
