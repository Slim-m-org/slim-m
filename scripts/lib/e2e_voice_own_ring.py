# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""How long after you start talking your own speaking ring lights.

A browser joins a call alone with a microphone that alternates silence and
speech-shaped voice. Its page samples the raw capture level every 10 ms and,
every 20 ms, whether any avatar carries the speaking suffix. The delay is the
gap between each speech onset in the capture and the next lit sample.

The delay alone cannot say which path lit the ring: a slow CI runner took as
long with the microphone's own gate as a fast machine takes waiting for the
SFU. So the page also notes when the SFU's speaker report arrives. A ring lit
by the gate can beat that report; one that waits for it never can.
"""
import json
import os
import struct
import time
import wave

import e2e_audio
import e2e_browsers
import e2e_labels as L
import make_fake_voice
from e2e_api import Api
from e2e_channel_row import _click_channel_row
from e2e_voice import _tap_label

SENDER = "quiet"
# Together not a multiple of the gate's 50 ms poll, so each onset meets the poll at another point.
SILENCE_SECONDS = 1.237
SPEECH_SECONDS = 0.8
MEASURE_SECONDS = 30
# Digital silence reads far below this; speech at the e2e level reads far above it.
QUIET_DB = -70.0
SPEECH_DB = -45.0
# What a person may wait, on a slow runner too; which path lit the ring is judged by MIN_AHEAD_SHARE.
MAX_MEDIAN_SECONDS = 0.25
# The SFU path scores 0, so this only leaves room for frames a slow runner draws late.
MIN_AHEAD_SHARE = 0.25
MIN_ONSETS = 10

MIC_JS = """
(function(){
  var rows = [];
  window.__e2eMic = {since: function(ms){ return rows.filter(function(r){ return r[0] >= ms; }); }};
  var md = navigator.mediaDevices;
  var gum = md.getUserMedia.bind(md);
  md.getUserMedia = function(c){
    return gum(c).then(function(stream){
      if (stream.getAudioTracks().length && !window.__e2eMicTapped) {
        window.__e2eMicTapped = true;
        var ctx = new AudioContext();
        var an = ctx.createAnalyser();
        an.fftSize = 512;
        ctx.createMediaStreamSource(stream).connect(an);
        var buf = new Float32Array(an.fftSize);
        setInterval(function(){
          an.getFloatTimeDomainData(buf);
          var s = 0; for (var i = 0; i < buf.length; i++) s += buf[i] * buf[i];
          rows.push([performance.now(), 10 * Math.log10(s / buf.length + 1e-12)]);
        }, 10);
      }
      return stream;
    });
  };
})()"""

# Notes each speakers_changed (field 10 of LiveKit's SignalResponse) that lists somebody as active.
REPORT_JS = """
(function(){
  var rows = [], Real = window.WebSocket;
  window.__e2eSfuReport = {since: function(ms){ return rows.filter(function(r){ return r[0] >= ms; }); }};
  function note(buffer){
    var b = new Uint8Array(buffer), active = false;
    if (b[0] !== 0x52) return;
    for (var i = 1; i < b.length - 1; i++) if (b[i] === 0x18 && b[i + 1] === 1) active = true;
    rows.push([performance.now(), active]);
  }
  window.WebSocket = class extends Real {
    constructor(url, protocols){
      if (protocols === undefined) super(url); else super(url, protocols);
      if (String(url).indexOf('/rtc') < 0) return;
      this.addEventListener('message', function(e){
        if (e.data instanceof ArrayBuffer) note(e.data);
        else if (e.data instanceof Blob) e.data.arrayBuffer().then(note);
      });
    }
  };
})();"""

RING_JS = """
(function(suffix){
  var rows = [];
  window.__e2eOwnRing = {since: function(ms){ return rows.filter(function(r){ return r[0] >= ms; }); }};
  setInterval(function(){
    var lit = false;
    document.querySelectorAll('flt-semantics').forEach(function(e){
      var t = (e.getAttribute('aria-label') || e.textContent || '').toLowerCase();
      if (t.indexOf(suffix) >= 0) lit = true;
    });
    rows.push([performance.now(), lit]);
  }, 20);
})(%s)"""


def write_gapped_voice(path):
    """One loop of silence then voice, long enough that the ring's hold has run out before each onset."""
    voice = list(make_fake_voice.samples())
    quiet = [0] * int(make_fake_voice.RATE * SILENCE_SECONDS)
    loud = voice[:int(make_fake_voice.RATE * SPEECH_SECONDS)]
    with wave.open(path, "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(make_fake_voice.RATE)
        out.writeframes(b"".join(struct.pack("<h", v) for v in quiet + list(loud)))


def speech_onsets(mic, quiet_db=QUIET_DB, speech_db=SPEECH_DB, quiet_ms=500):
    """Times (ms) where the capture goes from at least `quiet_ms` of silence to speech."""
    onsets, quiet_since = [], None
    for t, db in mic:
        if db < quiet_db:
            quiet_since = t if quiet_since is None else quiet_since
        elif db > speech_db:
            if quiet_since is not None and t - quiet_since >= quiet_ms:
                onsets.append(t)
            quiet_since = None
    return onsets


def onset_delays(onsets, ring):
    """Seconds from each onset to the next lit ring sample at or after it; None if it never lit."""
    out = []
    for onset in onsets:
        lit = next((t for t, on in ring if t >= onset and on), None)
        out.append(None if lit is None else (lit - onset) / 1000.0)
    return out


def median(values):
    ordered = sorted(values)
    return ordered[len(ordered) // 2]


def ahead_of_report(ring_delays, report_delays):
    """`(ahead, compared)`: onsets whose ring lit before the SFU's report, of those that had both."""
    both = [(ring, report) for ring, report in zip(ring_delays, report_delays)
            if ring is not None and report is not None]
    return sum(ring < report for ring, report in both), len(both)


def own_ring_lights_promptly(server, secret, sign_in, admin_api):
    e2e_browsers.register(server, admin_api, SENDER, secret)
    Api(server).login(SENDER, secret, device="e2e-ownring")
    path = os.path.join(e2e_browsers.work_dir(), "own-ring-voice.wav")
    write_gapped_voice(path)
    with e2e_browsers.browser(SENDER, path) as page, e2e_audio.installed(page, MIC_JS + ";" + REPORT_JS):
        sign_in(page, server, SENDER, secret)
        e2e_browsers.dismiss_welcome(page)
        try:
            _click_channel_row(page, L.VOICE_CHANNEL)
            page.wait_for(L.LEAVE_CALL)
            page.ev(RING_JS % json.dumps(L.SPEAKING.lower()))
            start = page.ev("performance.now()")
            time.sleep(MEASURE_SECONDS)
            mic = json.loads(page.ev("JSON.stringify(window.__e2eMic.since(%s))" % start) or "[]")
            ring = json.loads(page.ev("JSON.stringify(window.__e2eOwnRing.since(%s))" % start) or "[]")
            reports = json.loads(page.ev("JSON.stringify(window.__e2eSfuReport.since(%s))" % start) or "[]")
        finally:
            if page.find(L.LEAVE_CALL):
                _tap_label(page, L.LEAVE_CALL, settle=3)
    onsets = speech_onsets(mic)
    delays = onset_delays(onsets, ring)
    for d in delays:
        print(f"  speech onset to own ring: {'never' if d is None else f'{d * 1000:.0f} ms'}")
    lit = [d for d in delays if d is not None]
    assert len(lit) >= MIN_ONSETS, f"only {len(lit)} of {len(delays)} speech onsets lit the own ring"
    print(f"  median {median(lit) * 1000:.0f} ms, worst {max(lit) * 1000:.0f} ms")
    ahead, compared = ahead_of_report(delays, onset_delays(onsets, reports))
    print(f"  {ahead} of {compared} lit before the SFU's own report arrived")
    assert compared >= MIN_ONSETS, f"only {compared} onsets had an SFU report to compare with"
    assert ahead >= compared * MIN_AHEAD_SHARE, f"only {ahead} of {compared} rings beat the SFU's report"
    assert median(lit) <= MAX_MEDIAN_SECONDS, f"own ring took {median(lit):.2f} s at the median"
