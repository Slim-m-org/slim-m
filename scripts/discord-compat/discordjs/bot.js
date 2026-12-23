// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/** An ordinary discord.js bot. Only the address differs from what one would write for Discord. */
const {
  ActionRowBuilder, ApplicationCommandType, AuditLogEvent, ButtonBuilder, ButtonStyle, Client, EmbedBuilder, Events,
  GatewayIntentBits, MessageFlags, ModalBuilder, Partials, SlashCommandBuilder, StringSelectMenuBuilder,
  TextInputBuilder, TextInputStyle, version,
} = require('discord.js');
const layouts = require('./layouts.js');

const say = (step, value = true) => console.log(JSON.stringify({ step, value }));
const failed = (where) => (error) => say('error', `${where}: ${error?.stack ?? error}`);
process.on('unhandledRejection', failed('unhandled'));

const client = new Client({
  rest: { api: `${process.env.API}/api` },
  partials: [Partials.Message, Partials.Reaction],
  intents: [GatewayIntentBits.Guilds, GatewayIntentBits.GuildMembers, GatewayIntentBits.GuildMessages,
    GatewayIntentBits.GuildMessageReactions, GatewayIntentBits.GuildModeration, GatewayIntentBits.MessageContent],
});

const commands = [
  new SlashCommandBuilder().setName('roll').setDescription('Rolls dice')
    .addIntegerOption((o) => o.setName('sides').setDescription('How many').setRequired(true).setMinValue(2))
    .addUserOption((o) => o.setName('for').setDescription('Whose roll')),
  new SlashCommandBuilder().setName('hand').setDescription('Shows your cards'),
  new SlashCommandBuilder().setName('slow').setDescription('Thinks first'),
  new SlashCommandBuilder().setName('report').setDescription('Opens a form'),
  new SlashCommandBuilder().setName('panel').setDescription('Shows a laid-out message'),
  new SlashCommandBuilder().setName('survey').setDescription('Opens a form with every kind of field'),
  new SlashCommandBuilder().setName('places').setDescription('Opens a form about places'),
  new SlashCommandBuilder().setName('city').setDescription('Finds a city')
    .addStringOption((o) => o.setName('name').setDescription('Which').setAutocomplete(true)),
  { name: 'Show name', type: ApplicationCommandType.User },
].map((c) => c.toJSON?.() ?? c);

const play = () => new ActionRowBuilder().addComponents(
  new ButtonBuilder().setCustomId('play').setLabel('Play').setStyle(ButtonStyle.Primary));

async function start() {
  const guild = client.guilds.cache.first();
  say('version', version);
  say('guild', { name: guild.name, owner: guild.ownerId, me: client.user.id });
  const made = await client.application.commands.set(commands, guild.id);
  say('commands', made.size);
  const members = await guild.members.fetch();
  say('members', members.size);
  const channel = guild.channels.cache.find((c) => c.name === 'general');
  const embed = new EmbedBuilder().setTitle('Ready').setDescription('Up and running').setColor(0x33aa55);
  const menu = new ActionRowBuilder().addComponents(new StringSelectMenuBuilder().setCustomId('pick')
    .addOptions({ label: 'Red', value: 'red' }, { label: 'Blue', value: 'blue' }));
  const hello = await channel.send({ embeds: [embed], components: [play(), menu] });
  await hello.react('\u2705');
  await channel.send({ content: 'a file', files: [{ attachment: Buffer.from('one two'), name: 'list.txt' }] });
  const draft = await channel.send('draft');
  await draft.edit('final');
  await draft.pin();
  await draft.reply('and an answer');
  const read = await channel.messages.fetch({ limit: 10 });
  say('history', read.size);
  say('pins', (await channel.messages.fetchPins()).items.length);
  const gone = await channel.send('gone soon');
  await gone.delete();
  await channel.sendTyping();
  say('ready');
}

/** What a moderation bot does all day, on the person who asked. */
async function moderate(message) {
  const { channel, guild, member } = message;
  const role = await guild.roles.create({ name: 'Helper', color: 0xff0000, reason: 'check' });
  await role.edit({ name: 'Helpers', hoist: true });
  await member.roles.add(role);
  await member.setNickname('Mo');
  await member.timeout(60_000, 'too loud');
  await member.timeout(null);
  await member.roles.remove(role);
  say('role', { name: role.name, color: role.color, hoist: role.hoist });
  await role.delete();
  const lines = [];
  for (const text of ['one', 'two', 'three']) lines.push(await channel.send(text));
  await lines[0].react('\u2705');
  await lines[0].react('\u274c');
  await lines[0].reactions.removeAll();
  await lines[1].react('\u2705');
  await lines[1].reactions.cache.first().remove();
  say('cleared', (await channel.bulkDelete(lines)).size);
  say('bans', (await guild.bans.fetch()).size);
  const log = await guild.fetchAuditLogs({ type: AuditLogEvent.MemberUpdate, limit: 10 });
  say('audit', log.entries.map((one) => ({ who: one.executor?.id, whom: one.target?.id, why: one.reason })));
}

async function command(it) {
  switch (it.commandName) {
    case 'roll': {
      const who = it.options.getUser('for') ?? it.user;
      return it.reply(`${who} rolled a ${it.options.getInteger('sides')}-sided die`);
    }
    case 'hand':
      return it.reply({ content: 'Your hand', components: [play()], flags: MessageFlags.Ephemeral });
    case 'slow':
      await it.deferReply();
      await it.editReply('Thought about it');
      return it.followUp('And more');
    case 'report': {
      const input = new TextInputBuilder().setCustomId('what').setLabel('What').setStyle(TextInputStyle.Short);
      return it.showModal(new ModalBuilder().setCustomId('form').setTitle('Report')
        .addComponents(new ActionRowBuilder().addComponents(input)));
    }
    case 'panel': {
      await it.reply(layouts.show());
      const read = await (await it.fetchReply()).fetch();
      return say('panel', read.components.map((one) => one.type));
    }
    case 'survey':
      return it.showModal(layouts.survey());
    case 'places':
      return it.showModal(layouts.places());
    case 'city':
      return it.reply(`City: ${it.options.getString('name')}`);
    case 'Show name':
      return it.reply(`That is ${it.targetUser.username}`);
  }
}

async function interaction(it) {
  if (it.isAutocomplete()) return it.respond([{ name: 'Berlin', value: `${it.options.getFocused()}rlin` }]);
  if (it.isCommand()) return command(it);
  if (it.isModalSubmit() && it.customId !== 'form') return it.reply(layouts.answers(it));
  if (it.isModalSubmit()) return it.reply(`Reported: ${it.fields.getTextInputValue('what')}`);
  if (it.isStringSelectMenu()) return it.reply(`Picked ${it.values.join()}`);
  if (it.isButton() && it.customId === 'next') return it.update(layouts.redrawn(it.message, 2, it.user.username));
  if (it.isButton()) return it.update({ content: `Played by ${it.user.username}`, components: [] });
}

client.once(Events.ClientReady, () => start().catch(failed('start')));
client.on(Events.InteractionCreate, (it) => interaction(it).catch(failed(`interaction ${it.type}`)));
client.on(Events.MessageCreate, (m) => {
  if (m.author.bot) return;
  say('heard', m.content);
  if (m.content === '!moderate') moderate(m).catch(failed('moderate'));
  if (m.content === '!leave') m.guild.leave().catch(failed('leave'));
});
client.on(Events.MessageBulkDelete, (all) => say('bulk', all.size));
client.on(Events.MessageReactionRemoveAll, () => say('reactions gone'));
client.on(Events.MessageReactionRemoveEmoji, (r) => say('emoji gone', r.emoji.name));
client.on(Events.GuildAuditLogEntryCreate, (one) => say('logged', one.action));
client.on(Events.GuildDelete, () => say('left'));
client.on(Events.MessageReactionAdd, (r, user) => { if (user.id !== client.user.id) say('reaction', r.emoji.name); });
client.on(Events.ShardResume, () => say('resumed'));
client.on(Events.Error, failed('client'));
client.login(process.env.TOKEN).catch(failed('login'));
