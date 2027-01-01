// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/** The browser friend's camera, screen, mouth and ears, all inside the page: no sound or picture device of the machine is touched. */
(() => {
  const media = navigator.mediaDevices;
  if (!media || window.labMedia) return;
  const list = media.enumerateDevices.bind(media);
  const hue = Math.floor(Math.random() * 360);

  // 16 columns, 2 rows of bits, framed top and bottom by a known row, so that a reader can find it at any size (pattern.py).
  const pattern = (draw, x, y, s, now) => {
    const bits = (window.labNumber << 14) | (Math.floor(now / 10) % 16384);
    for (let c = 0; c < 16; c++) {
      const on = (bits >> (15 - c)) & 1;
      [c % 2 === 0, on, !on, c % 2 === 1].forEach((white, r) => { draw.fillStyle = white ? '#fff' : '#000'; draw.fillRect(x + c * s, y + r * s, s, s); });
    }
  };

  const film = (width, height, block) => {
    const canvas = Object.assign(document.createElement('canvas'), {width, height}), draw = canvas.getContext('2d');
    const paint = () => {
      const now = Date.now();
      draw.fillStyle = `hsl(${hue + 30 * Math.sin(now / 900)} 60% 50%)`;
      draw.fillRect(0, 0, width, height);
      draw.fillStyle = '#fff';
      draw.fillRect(width / 2 + width * 0.4 * Math.sin(now / 700) - 20, height * 0.8, 40, 40);
      pattern(draw, (width - 16 * block) / 2, height * 0.3, block, now);
    };
    paint();
    const clock = setInterval(paint, 40), track = canvas.captureStream(25).getVideoTracks()[0];
    track.addEventListener('ended', () => clearInterval(clock));
    return track;
  };

  // The mouth is a wire that is always open; sentences are played into it.
  let mouth = null;
  const ours = new WeakSet();
  const theMouth = () => {
    if (!mouth) {
      const context = new AudioContext({sampleRate: 48000});
      ours.add(context);
      mouth = {context, wire: context.createMediaStreamDestination()};
    }
    mouth.context.resume();
    return mouth;
  };

  const device = (kind, id, label) => ({deviceId: id, groupId: 'lab', kind, label, toJSON() { return this; }});
  media.enumerateDevices = async () => [device('audioinput', 'default', 'Lab microphone'), device('videoinput', 'lab-camera', 'Lab camera'),
    ...(await list()).filter(d => d.kind === 'audiooutput')];
  media.getUserMedia = async want => {
    const stream = new MediaStream();
    if (want && want.audio) stream.addTrack(theMouth().wire.stream.getAudioTracks()[0].clone());
    if (want && want.video) stream.addTrack(film(640, 480, 32));
    return stream;
  };
  media.getDisplayMedia = async () => new MediaStream([film(1280, 720, 60)]);

  // The ears hear what the page would send to the loudspeaker: sound graphs, and elements with their volume.
  const heard = [];
  const listenTo = (stream, level) => heard.push({stream, level, node: null});
  const outs = new Map(), {connect, disconnect} = AudioNode.prototype;
  AudioNode.prototype.connect = function (to, ...more) {
    const done = connect.call(this, to, ...more);
    if (to instanceof AudioDestinationNode && this.context instanceof AudioContext && !ours.has(this.context)) {
      if (!outs.has(this.context)) {
        const out = this.context.createMediaStreamDestination();
        outs.set(this.context, out);
        listenTo(out.stream, () => 1);
      }
      connect.call(this, outs.get(this.context), ...more.slice(0, 1));
    }
    return done;
  };
  AudioNode.prototype.disconnect = function (...from) {
    if (from[0] instanceof AudioDestinationNode && outs.has(this.context)) disconnect.call(this, outs.get(this.context));
    return disconnect.apply(this, from);
  };
  const source = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'srcObject');
  Object.defineProperty(HTMLMediaElement.prototype, 'srcObject', {...source, set(stream) {
    source.set.call(this, stream);
    if (stream) listenTo(stream, () => (this.srcObject !== stream || this.muted || this.paused ? 0 : this.volume));
  }});

  const REEL = `registerProcessor('lab-reel', class extends AudioWorkletProcessor {
    constructor() { super(); this.part = new Int16Array(1280); this.at = 0; }
    process([input]) {
      const from = input[0];
      for (let i = 0; i < 128; i++) this.part[this.at++] = from ? Math.max(-1, Math.min(1, from[i])) * 32767 : 0;
      if (this.at === this.part.length) { this.port.postMessage({part: this.part, at: Date.now() / 1000}); this.at = 0; }
      return true;
    }
  });`;
  const RATE = 16000;
  let tape = null, reels = null;
  const reel = name => {
    const node = new AudioWorkletNode(tape, 'lab-reel', {numberOfOutputs: 1, channelCount: 1, channelCountMode: 'explicit'});
    const kept = {node, parts: null, count: 0, lost: 0, start: Infinity, last: 0};
    node.port.onmessage = ({data: {part, at}}) => {
      if (!kept.parts) return;
      // A busy machine's sound clock stands still at times: silence in the gap keeps what follows at its own time.
      const gap = Math.round((at - kept.start) * RATE) - kept.count - part.length;
      if (gap > RATE / 4 && kept.count) {
        kept.parts.push(new Int16Array(gap));
        kept.count += gap;
        kept.lost += gap;
      }
      kept.parts.push(part);
      kept.count += part.length;
      kept.last = at;
      // The sound card takes several pieces at once now and then but never late ones early: the earliest reckoning is the right one.
      kept.start = Math.min(kept.start, at - kept.count / RATE);
    };
    connect.call(node, tape.destination);
    return kept;
  };
  const tick = () => {
    if (mouth && !mouth.taped) mouth.taped = connect.call(tape.createMediaStreamSource(mouth.wire.stream), reels.mouth.node);
    for (const one of heard) {
      if (!one.node && one.stream.getAudioTracks().length) {
        one.node = tape.createGain();
        connect.call(tape.createMediaStreamSource(one.stream), one.node);
        connect.call(one.node, reels.ears.node);
      }
      if (one.node) one.node.gain.value = one.level();
    }
  };

  window.labMedia = {
    async say(wave) {
      const {context, wire} = theMouth();
      const player = context.createBufferSource();
      player.buffer = await context.decodeAudioData(Uint8Array.from(atob(wave), c => c.charCodeAt(0)).buffer);
      connect.call(player, wire);
      player.start();
      return Date.now() / 1000;
    },
    async record() {
      if (!tape) {
        // No sound card under the tape: its stalls are not the app's.
        tape = new AudioContext({sampleRate: RATE, sinkId: {type: 'none'}});
        ours.add(tape);
        await tape.audioWorklet.addModule(URL.createObjectURL(new Blob([REEL], {type: 'text/javascript'})));
        reels = {ears: reel('ears'), mouth: reel('mouth')};
        setInterval(tick, 50);
      }
      theMouth();
      await tape.resume();
      for (const kept of Object.values(reels)) Object.assign(kept, {parts: [], count: 0, lost: 0, start: Infinity});
      return tape.state;
    },
    async stop() {
      const told = {};
      for (const [name, kept] of Object.entries(reels || {})) {
        if (!kept.parts) continue;
        const whole = new Blob(kept.parts), read = new FileReader();
        await new Promise(done => { read.onload = done; read.readAsDataURL(whole); });
        told[name] = {start: kept.start, missing: kept.lost / RATE + kept.last - kept.start - kept.count / RATE, data: read.result.split(',')[1] || ''};
        kept.parts = null;
      }
      return told;
    },
  };
})();
