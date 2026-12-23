// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/** Messages laid out with the newer components, and a form with every kind of field. */
const zlib = require('node:zlib');
const {
  ActionRowBuilder, ButtonBuilder, ButtonStyle, ChannelSelectMenuBuilder, CheckboxBuilder, CheckboxGroupBuilder,
  ContainerBuilder, FileBuilder, LabelBuilder, MediaGalleryBuilder, MessageFlags, ModalBuilder, RadioGroupBuilder,
  SectionBuilder, SeparatorBuilder, SeparatorSpacingSize, StringSelectMenuBuilder, TextDisplayBuilder,
  TextInputBuilder, TextInputStyle, ThumbnailBuilder, UserSelectMenuBuilder,
} = require('discord.js');

/** A plain coloured picture, so that nothing has to be fetched. */
function picture(width, height, [red, green, blue]) {
  const chunk = (name, data) => {
    const body = Buffer.concat([Buffer.from(name), data]);
    const [size, sum] = [Buffer.alloc(4), Buffer.alloc(4)];
    size.writeUInt32BE(data.length);
    sum.writeUInt32BE(zlib.crc32(body));
    return Buffer.concat([size, body, sum]);
  };
  const head = Buffer.alloc(13);
  head.writeUInt32BE(width, 0);
  head.writeUInt32BE(height, 4);
  head.set([8, 2, 0, 0, 0], 8);
  const row = Buffer.concat([Buffer.from([0]), Buffer.alloc(width * 3, Buffer.from([red, green, blue]))]);
  const rows = zlib.deflateSync(Buffer.concat(new Array(height).fill(row)));
  const start = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  return Buffer.concat([start, chunk('IHDR', head), chunk('IDAT', rows), chunk('IEND', Buffer.alloc(0))]);
}

const text = (content) => new TextDisplayBuilder().setContent(content);
const button = (id, label, style) => new ButtonBuilder().setCustomId(id).setLabel(label).setStyle(style);

function panel(round, by) {
  const cover = new ThumbnailBuilder({ media: { url: 'attachment://cover.png' }, description: 'The cover' });
  return new ContainerBuilder().setAccentColor(0xe08a3c)
    .addSectionComponents(new SectionBuilder().setThumbnailAccessory(cover)
      .addTextDisplayComponents(text('### Now playing'), text(by ? `Round ${round}, by ${by}` : `Round ${round}`)))
    .addSeparatorComponents(new SeparatorBuilder().setSpacing(SeparatorSpacingSize.Large))
    .addSectionComponents(new SectionBuilder().setButtonAccessory(button('next', 'Next', ButtonStyle.Success))
      .addTextDisplayComponents(text('Take the next round')))
    .addActionRowComponents(new ActionRowBuilder().addComponents(
      button('stop', 'Stop', ButtonStyle.Danger),
      new ButtonBuilder().setLabel('Rules').setStyle(ButtonStyle.Link).setURL('https://example.com/rules')))
    .addActionRowComponents(new ActionRowBuilder().addComponents(new StringSelectMenuBuilder().setCustomId('speed')
      .addOptions({ label: 'Slow', value: 'slow' }, { label: 'Fast', value: 'fast' })));
}

const files = () => [
  { attachment: picture(160, 160, [80, 110, 200]), name: 'cover.png' },
  { attachment: picture(240, 160, [200, 90, 90]), name: 'one.png' },
  { attachment: picture(160, 240, [90, 170, 110]), name: 'two.png' },
  { attachment: Buffer.from('a b c'), name: 'list.txt' },
];

const show = () => ({
  flags: MessageFlags.IsComponentsV2,
  files: files(),
  components: [
    text('# Tonight\nEverything in **one** message'),
    panel(1),
    new MediaGalleryBuilder().addItems(
      { media: { url: 'attachment://one.png' }, description: 'Red' },
      { media: { url: 'attachment://two.png' }, description: 'Green', spoiler: true }),
    new FileBuilder().setURL('attachment://list.txt'),
  ],
});

/** The same message with its panel redrawn, the way a music bot does it. */
function redrawn(message, round, by) {
  const [first, , ...rest] = message.components;
  return { flags: MessageFlags.IsComponentsV2, components: [first, panelOf(message, round, by), ...rest] };
}

function panelOf(message, round, by) {
  const next = panel(round, by);
  const cover = message.components[1].components[0].accessory.media.url;
  next.components[0].accessory.setURL(cover);
  return next;
}

const label = (name, set, description) => {
  const made = new LabelBuilder().setLabel(name);
  if (description) made.setDescription(description);
  return set(made);
};

const survey = () => new ModalBuilder().setCustomId('survey').setTitle('Survey')
  .addTextDisplayComponents(text('Takes **a minute**.'))
  .addLabelComponents(
    label('Why', (one) => one.setTextInputComponent(
      new TextInputBuilder().setCustomId('why').setStyle(TextInputStyle.Short))),
    label('Days', (one) => one.setStringSelectMenuComponent(new StringSelectMenuBuilder().setCustomId('days')
      .setMinValues(1).setMaxValues(2).addOptions(
        { label: 'Monday', value: 'mon', description: 'Evening' }, { label: 'Friday', value: 'fri' },
        { label: 'Sunday', value: 'sun' })), 'One or two'),
    label('With', (one) => one.setUserSelectMenuComponent(
      new UserSelectMenuBuilder().setCustomId('with').setRequired(false).setMaxValues(3))),
    label('Size', (one) => one.setRadioGroupComponent(new RadioGroupBuilder().setCustomId('size')
      .addOptions({ label: 'Small', value: 's' }, { label: 'Large', value: 'l' }))),
    label('Sure', (one) => one.setCheckboxComponent(new CheckboxBuilder().setCustomId('sure')), 'No way back'));

const places = () => new ModalBuilder().setCustomId('places').setTitle('Places').addLabelComponents(
  label('Where', (one) => one.setChannelSelectMenuComponent(new ChannelSelectMenuBuilder().setCustomId('where'))),
  label('Extras', (one) => one.setCheckboxGroupComponent(new CheckboxGroupBuilder().setCustomId('extras')
    .addOptions({ label: 'Music', value: 'music' }, { label: 'Food', value: 'food', default: true }))));

function answers(it) {
  const { fields } = it;
  if (it.customId === 'places') {
    const where = fields.getSelectedChannels('where').first().name;
    return `Places: ${where} ${fields.getCheckboxGroup('extras').join()}`;
  }
  const people = fields.getSelectedUsers('with')?.map((one) => one.username) ?? [];
  return `Survey: ${fields.getTextInputValue('why')} ${fields.getStringSelectValues('days').join()} `
    + `${people.join()} ${fields.getRadioGroup('size')} ${fields.getCheckbox('sure')}`;
}

module.exports = { answers, places, redrawn, show, survey };
