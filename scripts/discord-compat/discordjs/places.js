// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/** What ticket, forum, voice and invite bots do with the places of a server, in discord.js's own words. */
const {
  ChannelType, Client, Events, GatewayIntentBits, PermissionFlagsBits, version,
} = require('discord.js');

const say = (step, value = true) => console.log(JSON.stringify({ step, value }));
const failed = (where) => (error) => say('error', `${where}: ${error?.stack ?? error}`);
process.on('unhandledRejection', failed('unhandled'));

const client = new Client({
  rest: { api: `${process.env.API}/api`, cdn: `${process.env.API}/cdn` },
  intents: [GatewayIntentBits.Guilds, GatewayIntentBits.GuildMembers, GatewayIntentBits.GuildMessages,
    GatewayIntentBits.GuildInvites],
});
const heard = [];
for (const name of ['ChannelCreate', 'ChannelDelete', 'ThreadCreate', 'InviteCreate', 'InviteDelete']) {
  client.on(Events[name], (it) => heard.push(`${name}:${it.code ?? it.name}`));
}
// Raw, because discord.js drops the thread itself when the reply to its own call comes first.
client.on(Events.Raw, ({ t, d }) => { if (t === 'THREAD_DELETE') heard.push(`gone:${d.id}`); });
client.on(Events.ChannelUpdate, (_, now) => heard.push(`ChannelUpdate:${now.name}`));
client.on(Events.ThreadUpdate, (_, now) => heard.push(`ThreadUpdate:${now.name}`));
client.on(Events.GuildUpdate, (_, now) => heard.push(`GuildUpdate:${now.name}`));
client.on(Events.ChannelPinsUpdate, (it) => heard.push(`ChannelPinsUpdate:${it.name}`));
client.on(Events.ThreadMembersUpdate, (added) => heard.push(`ThreadMembersUpdate:${added.size}`));

const sleep = (ms) => new Promise((done) => { setTimeout(done, ms); });
async function hear(what) {
  for (let i = 0; i < 100 && !heard.includes(what); i++) await sleep(50);
  if (!heard.includes(what)) throw new Error(`never heard ${what}, only ${heard.join(' ')}`);
}
/** For what discord.js only knows from the event that follows a call. */
async function until(what, test) {
  for (let i = 0; i < 100 && !test(); i++) await sleep(50);
  if (!test()) throw new Error(`${what} never came`);
}
function same(what, given, right) {
  if (JSON.stringify(given) !== JSON.stringify(right)) {
    throw new Error(`${what}: ${JSON.stringify(given)} is not ${JSON.stringify(right)}`);
  }
}
/** Waits until the person's side has looked. */
const looked = {};
client.on(Events.MessageCreate, (m) => { if (!m.author.bot) looked[m.id] = true; });
async function look(step, value) {
  const before = Object.keys(looked).length;
  say(step, value);
  for (let i = 0; i < 400 && Object.keys(looked).length === before; i++) await sleep(50);
}

async function channels(guild, member) {
  const category = await guild.channels.create({ name: 'Tickets', type: ChannelType.GuildCategory });
  const ticket = await guild.channels.create({
    name: 'Ticket 1', parent: category, topic: 'Opened by a member',
    permissionOverwrites: [
      { id: guild.id, deny: [PermissionFlagsBits.ViewChannel] },
      { id: member.id, allow: [PermissionFlagsBits.ViewChannel, PermissionFlagsBits.SendMessages] },
      { id: client.user.id, allow: [PermissionFlagsBits.ViewChannel] },
    ],
  });
  same('ticket', [ticket.name, ticket.parentId, ticket.topic], ['ticket-1', category.id, 'Opened by a member']);
  same('member sees', ticket.permissionsFor(member).has(PermissionFlagsBits.ViewChannel), true);
  same('everyone sees', ticket.permissionsFor(guild.roles.everyone).has(PermissionFlagsBits.ViewChannel), false);
  await hear('ChannelCreate:Tickets');
  await hear('ChannelCreate:ticket-1');
  await look('ticket', ticket.name);
  await ticket.permissionOverwrites.edit(member.id, { SendMessages: false });
  await until('closed', () => !ticket.permissionsFor(member).has(PermissionFlagsBits.SendMessages));
  await ticket.permissionOverwrites.delete(member.id);
  await ticket.edit({ name: 'closed-1', topic: 'Done', rateLimitPerUser: 10, nsfw: true });
  await hear('ChannelUpdate:closed-1');
  same('edited', [ticket.rateLimitPerUser, ticket.nsfw], [10, true]);
  const second = await guild.channels.create({ name: 'second', parent: category });
  await second.setPosition(0);
  await guild.channels.setPositions([{ channel: ticket.id, position: 0 }, { channel: second.id, position: 1 }]);
  await second.lockPermissions();
  const room = await guild.channels.create({ name: 'Room of Mia', type: ChannelType.GuildVoice, parent: category, userLimit: 4 });
  same('room', [room.name, room.userLimit], ['Room of Mia', 4]);
  for (const one of [room, second, ticket, category]) await one.delete();
  await hear('ChannelDelete:closed-1');
  say('channels');
}

async function threads(guild, member) {
  const general = guild.channels.cache.find((c) => c.name === 'general');
  const message = await general.send('Suggestion: more colours');
  const talk = await message.startThread({ name: 'Talk about it' });
  await talk.send('What do you think?');
  same('talk', [talk.name, talk.parentId, talk.id], ['Talk about it', general.id, message.id]);
  await hear('ThreadCreate:Talk about it');
  const ticket = await general.threads.create({ name: 'Ticket 2', type: ChannelType.PrivateThread, invitable: false });
  await ticket.members.add(member.id);
  await hear('ThreadMembersUpdate:1');
  same('people', (await ticket.members.fetch()).size, 2);
  await look('private thread', ticket.name);
  await ticket.setName('Closed 2');
  await ticket.setLocked(true);
  await ticket.setArchived(true);
  await hear('ThreadUpdate:Closed 2');
  same('active', (await general.threads.fetchActive()).threads.map((t) => t.name), ['Talk about it']);
  const away = await general.threads.fetchArchived({ type: 'private', fetchAll: true });
  same('away', away.threads.map((t) => t.name), ['Closed 2']);
  await ticket.delete();
  await talk.leave();
  await talk.join();
  await talk.delete();
  await hear(`gone:${talk.id}`);
  const forum = await guild.channels.create({ name: 'help', type: ChannelType.GuildForum });
  const post = await forum.threads.create({ name: 'It does not start', message: { content: 'Since today' } });
  same('post', (await post.fetchStarterMessage()).content, 'Since today');
  await post.setArchived(true);
  await forum.delete();
  say('threads');
}

async function invites(guild) {
  const general = guild.channels.cache.find((c) => c.name === 'general');
  const invite = await general.createInvite({ maxAge: 3600, maxUses: 2, unique: true, reason: 'check' });
  await hear(`InviteCreate:${invite.code}`);
  const all = await guild.invites.fetch();
  same('listed', [all.get(invite.code).uses, all.get(invite.code).inviterId], [0, client.user.id]);
  same('read', (await client.fetchInvite(invite.code)).guild.id, guild.id);
  await look('invite', invite.code);
  await invite.delete();
  await hear(`InviteDelete:${invite.code}`);
  say('invites');
}

async function settings(guild) {
  const before = guild.name;
  const icon = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
  await guild.edit({ name: 'Renamed', icon });
  await hear('GuildUpdate:Renamed');
  if (!guild.iconURL()) throw new Error('no icon');
  await guild.edit({ name: before, icon: null });
  same('counts', (await guild.fetch()).approximateMemberCount >= 3, true);
  same('regions', (await client.fetchVoiceRegions()).size, 1);
  same('preview', (await client.fetchGuildPreview(guild.id)).name, before);
  const general = guild.channels.cache.find((c) => c.name === 'general');
  await (await general.send('pin me')).pin();
  await hear('ChannelPinsUpdate:general');
  say('settings');
}

async function start() {
  const guild = client.guilds.cache.first();
  say('version', version);
  const members = await guild.members.fetch();
  const member = members.find((m) => m.user.username === 'member');
  await channels(guild, member);
  await threads(guild, member);
  await invites(guild);
  await settings(guild);
  say('done');
}

client.once(Events.ClientReady, () => start().catch(failed('start')));
client.on(Events.Error, failed('client'));
client.rest.on('rateLimited', (it) => say('waits', `${it.method} ${it.route} for ${it.timeToReset} ms`));
client.login(process.env.TOKEN).catch(failed('login'));
