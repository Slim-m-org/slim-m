// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/** The browser friend's camera, screen, mouth and ears, all inside the page: no sound or picture device of the machine is touched. */
(() => {
  const media = navigator.mediaDevices;
  if (!media || window.labMedia) return;
  // The app keeps its peer connections to itself, so each one is noted as it is made, to ask it for its numbers.
  const peers = [], Peer = window.RTCPeerConnection;
  window.RTCPeerConnection = class extends Peer { constructor(...given) { super(...given); peers.push(this); } };
  const HEARD = ['jitterBufferDelay', 'jitterBufferTargetDelay', 'jitterBufferMinimumDelay', 'jitterBufferEmittedCount', 'removedSamplesForAcceleration', 'insertedSamplesForDeceleration',
    'concealedSamples', 'totalSamplesReceived', 'packetsReceived', 'packetsLost', 'packetsDiscarded', 'retransmittedPacketsReceived', 'fecPacketsReceived', 'nackCount'];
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
      // A wire with nothing on it makes no pieces at all, and its silence would read as a hole in the recording.
      const hush = context.createConstantSource();
      hush.offset.value = 0;
      hush.connect(mouth.wire);
      hush.start();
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
  const listenTo = (stream, level) => heard.push({stream, level, id: heard.length});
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

  // No sound graph and no clock of our own under the tape: every piece of a track is read as it was made, and a busy page reads late but loses none.
  const RATE = 16000;
  let taping = null;
  const sources = new Map();
  const follow = (key, name, track, level) => {
    // A track of someone who left stays ended in the page, and a reader for it cannot be made.
    if (sources.has(key) || track.readyState === 'ended') return;
    const reader = new MediaStreamTrackProcessor({track, maxBufferSize: 6000}).readable.getReader();
    // `first` and `start` are the track's own time and the wall time of its first sample.
    const source = {name, track, reader, parts: [], first: null, start: Infinity, end: 0, lost: 0};
    sources.set(key, source);
    (async () => {
      for (;;) {
        const {value: frame, done} = await reader.read();
        if (done) return;
        const count = frame.numberOfFrames, rate = frame.sampleRate, plane = new Float32Array(count), sum = new Float32Array(count);
        for (let n = 0; n < frame.numberOfChannels; n++) {
          frame.copyTo(plane, {planeIndex: n, format: 'f32-planar'});
          for (let i = 0; i < count; i++) sum[i] += plane[i] / frame.numberOfChannels;
        }
        if (source.first === null) source.first = frame.timestamp;
        // Appended, never laid over what is there: only a real hole in the track's own time moves the rest on.
        let at = (frame.timestamp - source.first) / 1e6;
        frame.close();
        if (at - source.end > 0.25) source.lost += at - source.end;
        else at = source.end;
        const part = new Float32Array(Math.round(count * RATE / rate)), loud = level();
        for (let j = 0; j < part.length; j++) {
          const from = Math.floor(j * rate / RATE), to = Math.max(from + 1, Math.floor((j + 1) * rate / RATE));
          let total = 0;
          for (let i = from; i < to; i++) total += sum[i];
          part[j] = total / (to - from) * loud;
        }
        source.parts.push({at, part});
        source.end = at + count / rate;
        source.start = Math.min(source.start, Date.now() / 1000 - source.end);
      }
    })().catch(() => {});
  };
  const tick = () => {
    if (!taping) return;
    if (mouth) follow(mouth, 'mouth', mouth.wire.stream.getAudioTracks()[0], () => 1);
    for (const one of heard) for (const track of one.stream.getAudioTracks()) follow(`${one.id} ${track.id}`, 'ears', track, one.level);
  };

  window.labMedia = {
    /** What every open connection says of incoming sound, and which way it goes. */
    async stats() {
      const told = [];
      for (const [peer, one] of peers.entries()) {
        if (one.connectionState === 'closed') continue;
        const all = [...(await one.getStats()).values()], by = new Map(all.map(s => [s.id, s]));
        const pair = by.get(all.find(s => s.type === 'transport')?.selectedCandidatePairId);
        for (const s of all.filter(s => s.type === 'inbound-rtp' && s.kind === 'audio')) {
          told.push({peer, ssrc: s.ssrc, codec: by.get(s.codecId)?.mimeType, over: by.get(pair?.localCandidateId)?.protocol, ...Object.fromEntries(HEARD.map(k => [k, s[k]]))});
        }
      }
      return told;
    },
    async say(wave) {
      const {context, wire} = theMouth();
      const player = context.createBufferSource();
      player.buffer = await context.decodeAudioData(Uint8Array.from(atob(wave), c => c.charCodeAt(0)).buffer);
      connect.call(player, wire);
      player.start();
      return Date.now() / 1000;
    },
    async record() {
      theMouth();
      for (const source of sources.values()) source.reader.cancel();
      sources.clear();
      taping = {begin: Date.now() / 1000, clock: taping?.clock ?? setInterval(tick, 50)};
      tick();
      return mouth.context.state;
    },
    async stop() {
      const told = {};
      if (!taping) return told;
      const {begin, clock} = taping, end = Date.now() / 1000;
      clearInterval(clock);
      taping = null;
      // What was made before now may still wait to be read.
      const behind = () => [...sources.values()].some(s => s.track.readyState === 'live' && !s.track.muted && s.start + s.end < end);
      while (behind() && Date.now() / 1000 - end < 5) await new Promise(done => setTimeout(done, 20));
      for (const name of ['ears', 'mouth']) {
        const mine = [...sources.values()].filter(s => s.name === name && s.parts.length);
        const whole = new Float32Array(Math.round((end - begin) * RATE));
        let missing = 0;
        for (const source of mine) {
          const first = Math.round((source.start - begin) * RATE);
          for (const {at, part} of source.parts) {
            const to = first + Math.round(at * RATE);
            for (let i = Math.max(0, -to); i < part.length && to + i < whole.length; i++) whole[to + i] += part[i];
          }
          const tail = source.track.readyState === 'live' && !source.track.muted ? Math.max(0, end - source.start - source.end) : 0;
          missing = Math.max(missing, source.lost + tail);
        }
        if (name === 'mouth' && !mine.length) missing = end - begin;
        const read = new FileReader(), pcm = Int16Array.from(whole, v => Math.max(-1, Math.min(1, v)) * 32767);
        await new Promise(done => { read.onload = done; read.readAsDataURL(new Blob([pcm])); });
        told[name] = {start: begin, missing, data: read.result.split(',')[1] || ''};
      }
      for (const source of sources.values()) source.reader.cancel();
      sources.clear();
      return told;
    },
  };
})();
