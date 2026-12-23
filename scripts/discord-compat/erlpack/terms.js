// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/** One connection in JSON and three in Erlang's terms, read by Discord's own erlpack: all have to hear the same. */
const { deepStrictEqual } = require('node:assert');
const { setTimeout } = require('node:timers/promises');
const zlib = require('node:zlib');
const { pack, unpack } = require('erlpack');
const WebSocket = require('ws');

const { API, TOKEN } = process.env;
const say = (step, value = true) => console.log(JSON.stringify({ step, value }));

/** How long one event may take, in milliseconds. */
const PATIENCE = 15_000;
const INTENTS = 1 | 1 << 1 | 1 << 9 | 1 << 10 | 1 << 15;
const COMPARED = ['GUILD_CREATE', 'MESSAGE_CREATE', 'MESSAGE_UPDATE', 'MESSAGE_REACTION_ADD', 'GUILD_MEMBERS_CHUNK'];

/** Opens one connection and keeps what it hears by the event's name. */
function listen(encoding, compress) {
  const compression = compress ? `&compress=${compress}` : '';
  const query = `v=10&encoding=${encoding}${compression}`;
  const socket = new WebSocket(`${API.replace('http', 'ws')}/gateway/?${query}`);
  const heard = {}, waiting = {};
  const inflate = zlib.createInflate({ flush: zlib.constants.Z_SYNC_FLUSH });
  const write = encoding === 'etf' ? pack : JSON.stringify;
  const take = (bytes) => {
    const frame = encoding === 'etf' ? unpack(bytes) : JSON.parse(bytes);
    if (frame.op === 10) {
      const properties = { os: 'linux', browser: 'check', device: 'check' };
      const presence = { status: 'online', since: Date.now(), afk: false, activities: [] };
      socket.send(write({ op: 2, d: { token: TOKEN, intents: INTENTS, properties, presence, shard: [0, 1] } }));
    }
    const name = frame.t ?? `op ${frame.op}`;
    heard[name] = frame.d;
    waiting[name]?.();
  };
  let parts = [];
  inflate.on('data', (part) => parts.push(part));
  socket.on('message', (bytes) => {
    if (!compress) return take(bytes);
    return inflate.write(bytes, () => setImmediate(() => {
      const whole = Buffer.concat(parts);
      parts = [];
      take(whole);
    }));
  });
  let trouble = '';
  socket.on('error', (error) => { trouble = ` (${error.message})`; });
  const closed = new Promise((done) => { socket.on('close', done); });
  const next = async (name) => {
    if (name in heard) return heard[name];
    const came = new Promise((done) => { waiting[name] = () => done(true); });
    const why = await Promise.race([came, closed.then((code) => `closed with ${code}${trouble}`), setTimeout(PATIENCE, 'too late')]);
    if (why !== true) throw new Error(`${encoding} ${compress ?? 'plain'}: no ${name}, ${why}; heard ${Object.keys(heard)}`);
    return heard[name];
  };
  return { closed, heard, next, send: (frame) => socket.send(write(frame)), raw: (bytes) => socket.send(bytes), end: () => socket.close(1000) };
}

async function rest(method, path, body) {
  const headers = { authorization: `Bot ${TOKEN}`, 'content-type': 'application/json' };
  const reply = await fetch(`${API}/api/v10${path}`, { method, headers, body: body && JSON.stringify(body) });
  if (!reply.ok) throw new Error(`${method} ${path}: ${reply.status} ${await reply.text()}`);
  return reply.status === 204 ? null : reply.json();
}

async function compare(compress) {
  const [plain, terms] = [listen('json'), listen('etf', compress)];
  const guild = await plain.next('GUILD_CREATE');
  const ready = await terms.next('READY');
  await terms.next('GUILD_CREATE');
  const channel = guild.channels.find((one) => one.type === 0).id;
  const sent = await rest('POST', `/channels/${channel}/messages`, {
    content: '1585267076865310447', nonce: '1585267076865310448',
    embeds: [{ title: 'é ✓', color: 0xffffff, fields: [{ name: 'a', value: '1', inline: true }] }],
    components: [{ type: 1, components: [{ type: 2, style: 1, label: 'x', custom_id: '1585267076865310449' }] }],
  });
  await rest('PATCH', `/channels/${channel}/messages/${sent.id}`, { content: 'changed' });
  await rest('PUT', `/channels/${channel}/messages/${sent.id}/reactions/%F0%9F%91%8D/@me`);
  const ask = { op: 8, d: { guild_id: guild.id, user_ids: [ready.user.id], limit: 0, query: undefined, nonce: 'n' } };
  for (const one of [plain, terms]) one.send(ask);
  for (const name of COMPARED) deepStrictEqual(await terms.next(name), await plain.next(name), name);
  terms.send({ op: 1, d: null });
  const answer = await terms.next('op 11');
  for (const one of [plain, terms]) one.end();
  return answer;
}

async function main() {
  for (const compress of [undefined, 'zlib-stream']) say(compress ?? 'plain', await compare(compress));
  const broken = listen('etf');
  await broken.next('GUILD_CREATE');
  broken.raw(Buffer.from([131, 104, 1, 97, 1]));
  say('broken', await broken.closed);
  say('done');
  process.exit(0);
}

main().catch((error) => {
  say('error', String(error?.stack ?? error));
  process.exit(1);
});
