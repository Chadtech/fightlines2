const assert = require('node:assert/strict');
const { readFileSync, mkdtempSync, rmSync } = require('node:fs');
const { execFileSync } = require('node:child_process');
const { tmpdir } = require('node:os');
const { join } = require('node:path');
const vm = require('node:vm');
const { createHash } = require('node:crypto');

const source = readFileSync('public/asset-loader.js', 'utf8') + '\n' + readFileSync('public/audio-manager.js', 'utf8');

function assertSeconds(actual, expected, message) {
  assert.ok(Math.abs(actual - expected) < 1e-9, `${message}: expected ${expected}, received ${actual}`);
}

function boot({
  loadFails = false,
  decodeFails = false,
  resumeFails = false,
  deferredLoad = false,
  firstLoadHangs = false,
  firstResumeStalls = false,
} = {}) {
  const events = {};
  const documentEvents = {};
  const warnings = [];
  const errors = [];
  const contexts = [];
  const voices = [];
  const gains = [];
  const panners = [];
  const requests = [];
  const requestedFiles = new Set();
  const document = { hidden: false, addEventListener(name, handler) { documentEvents[name] = handler; } };
  let now = 0;
  let releaseLoad;
  const ready = deferredLoad ? new Promise(resolve => { releaseLoad = resolve; }) : Promise.resolve();
  class AudioContext {
    constructor() {
      this.state = 'suspended';
      this.destination = {};
      this.currentTime = 0;
      this.decodes = 0;
      this.resumeAttempts = 0;
      contexts.push(this);
    }
    async resume() {
      this.resumeAttempts += 1;
      if (resumeFails) throw new Error('resume denied');
      if (firstResumeStalls && this.resumeAttempts === 1) return new Promise(() => {});
      this.state = 'running';
    }
    createGain() {
      const gain = { gain: {
        value: 1,
        ramps: [],
        setValueAtTime(value) { this.value = value; },
        linearRampToValueAtTime(value, time) { this.value = value; this.ramps.push({ value, time }); },
        cancelScheduledValues() {},
      }, connect(destination) { this.destination = destination; }, disconnect() { this.disconnected = true; } };
      gains.push(gain);
      this.master ??= gain;
      return gain;
    }
    createStereoPanner() {
      const panner = { pan: {
        value: 0,
        setValueAtTime(value) { this.value = value; },
        linearRampToValueAtTime(value) { this.value = value; },
        cancelScheduledValues() {},
      }, connect(destination) { this.destination = destination; }, disconnect() { this.disconnected = true; } };
      panners.push(panner);
      return panner;
    }
    async decodeAudioData() {
      this.decodes += 1;
      if (decodeFails) throw new Error('invalid audio');
      return { decoded: true, duration: 6 };
    }
    createBufferSource() {
      const voice = {
        started: false, stopped: false, disconnected: false,
        connect(destination) { this.destination = destination; },
        start(when = 0, offset = 0) { this.started = true; this.offset = offset; },
        stop(when = 0) { this.stopped = true; this.stopsAt = when; },
        disconnect() { this.disconnected = true; },
        finish() { this.onended(); },
      };
      voices.push(voice);
      return voice;
    }
  }
  const sandbox = {
    AudioContext, document, AbortController, setTimeout, clearTimeout,
    reportError(failure) { errors.push(JSON.parse(JSON.stringify(failure))); },
    Math: Object.assign(Object.create(Math), { random: (() => {
      let seed = 1;
      return () => { seed = (seed * 16807) % 2147483647; return seed / 2147483647; };
    })() }),
    performance: { now: () => now },
    async fetch(url) {
      assert.ok(url.startsWith('audio/'), `audio URL must be document-relative: ${url}`);
      requests.push(url);
      const firstRequest = !requestedFiles.has(url);
      requestedFiles.add(url);
      if (firstLoadHangs && firstRequest) return new Promise(() => {});
      await ready;
      return { ok: !loadFails, status: loadFails ? 404 : 200, arrayBuffer: async () => new ArrayBuffer(8) };
    },
    addEventListener(name, handler) { events[name] = handler; },
    console: { warn(...args) { warnings.push(args); } },
  };
  vm.createContext(sandbox);
  sandbox.assetTimeoutMs = firstLoadHangs ? 5 : 15000;
  vm.runInContext(source + '\nthis.audio = createAudioManager(reportError, createAssetLoader({ retryDelayMs: 0, timeoutMs: assetTimeoutMs }));', sandbox);
  return {
    audio: sandbox.audio, contexts, voices, gains, panners, requests, warnings, errors, document, events, documentEvents,
    advance(ms) { now += ms; },
    release() { releaseLoad(); },
    async gesture(name = 'pointerdown') {
      events[name]({ isTrusted: true, pointerType: 'mouse' });
      await new Promise(resolve => setImmediate(resolve));
    },
  };
}

async function main() {
  const ambienceManifest = JSON.parse(readFileSync('public/audio/ambience/sources.json', 'utf8'));
  assert.equal(ambienceManifest.clips.length, 5);
  for (const clip of ambienceManifest.clips) {
    const bytes = readFileSync(`public/audio/ambience/${clip.file}`);
    assert.equal(bytes.subarray(0, 4).toString(), 'OggS', `${clip.environment} is packaged as Ogg`);
    assert.equal(createHash('sha256').update(bytes).digest('hex'), clip.sha256);
    assert.equal(clip.license, 'CC0 1.0');
    assert.equal(clip.loopDurationSeconds, 20);
  }
  assert.equal(ambienceManifest.clips.find(clip => clip.environment === 'plains').sourcePage,
    'https://freesound.org/people/felix.blume/sounds/215414/', 'plains uses approved Oklahoma choice C');
  for (const name of ['received', 'sent']) {
    const chatManifest = JSON.parse(readFileSync(`public/audio/chat-${name}-radio-v1.json`, 'utf8'));
    const chatBytes = readFileSync(`public/audio/${chatManifest.file}`);
    assert.equal(chatBytes.subarray(0, 4).toString(), 'OggS', 'chat recording is packaged as Ogg');
    assert.equal(createHash('sha256').update(chatBytes).digest('hex'), chatManifest.sha256);
    assert.equal(chatManifest.license, 'CC0 1.0 Universal');
  }
  const lobbyManifest = JSON.parse(readFileSync('public/audio/lobby-presence-v1.json', 'utf8'));
  for (const clip of lobbyManifest.clips) {
    const bytes = readFileSync(`public/audio/${clip.file}`);
    assert.equal(bytes.subarray(0, 4).toString(), 'OggS', 'lobby recording is packaged as Ogg');
    assert.equal(createHash('sha256').update(bytes).digest('hex'), clip.sha256);
  }

  const mixer = boot();
  const mix = { master: 40, combat: 70, movement: 30, ambience: 20, interface: 60 };
  await mixer.audio.handleEvent({ volumes: mix });
  await mixer.gesture();
  assert.equal(mixer.contexts[0].master.gain.value, 0.4, 'saved master volume applies before unlocking');
  await mixer.audio.handleEvent({ play: 'affirm' });
  await mixer.audio.handleEvent({ play: 'tankFire' });
  await mixer.audio.handleEvent({ movement: [{ unitId: 'mixer-truck', sound: 'truck' }] });
  await mixer.audio.handleEvent({ ambience: [{ environment: 'plains', pan: 0 }] });
  await mixer.audio.handleEvent({ infantryFire: [{ unitId: 'mixer-infantry', elapsedMs: 0, remainingMs: 1000 }] });
  const uiBus = mixer.voices[0].destination;
  const combatBus = mixer.voices[1].destination;
  const movementBus = mixer.voices[2].destination.destination;
  const ambienceBus = mixer.panners[0].destination;
  assert.equal(uiBus.gain.value, 0.6);
  assert.equal(combatBus.gain.value, 0.7);
  assert.equal(movementBus.gain.value, 0.3);
  assert.equal(ambienceBus.gain.value, 0.2);
  assert.equal(mixer.voices[4].destination.destination, combatBus, 'infantry fire uses combat volume');
  for (const play of ['movementCollision', 'truckLoad', 'truckUnload']) {
    const count = mixer.voices.length;
    await mixer.audio.handleEvent({ play });
    assert.equal(mixer.voices.length, count + 1);
    assert.equal(mixer.voices.at(-1).destination, movementBus, play + ' uses movement volume');
  }
  await mixer.audio.handleEvent({ play: 'combatSpotlight' });
  assert.equal(mixer.voices.at(-1).destination, combatBus, 'combat spotlight uses combat volume');
  await mixer.audio.handleEvent({ volumes: { ...mix, combat: 0, movement: 55 } });
  assert.equal(combatBus.gain.value, 0, 'changing volume affects voices already playing');
  assert.equal(movementBus.gain.value, 0.55);
  assert.equal(uiBus.gain.value, 0.6, 'channels remain independent');
  assert.ok(mixer.voices.slice(0, 4).every(voice => !voice.stopped), 'adjustments preserve current playback timing');
  await mixer.audio.handleEvent({ muted: true });
  await mixer.audio.handleEvent({ volumes: { ...mix, master: 90 } });
  assert.equal(mixer.contexts[0].master.gain.value, 0, 'volume adjustments respect mute');
  await mixer.audio.handleEvent({ muted: false });
  assert.equal(mixer.contexts[0].master.gain.value, 0.9);
  await mixer.audio.handleEvent({ volumes: { ...mix, combat: 101 } });
  assert.equal(combatBus.gain.value, 0.7, 'invalid mixes cannot partially change a channel');
  assert.equal(mixer.errors[0].operation, 'invalid volumes');
  await mixer.audio.handleEvent({ play: 'chatReceived' });
  assert.equal(mixer.voices.at(-1).destination, uiBus, 'incoming chat uses the interface volume bus');
  const receivedBuffer = mixer.voices.at(-1).buffer;
  const beforeSend = mixer.voices.length;
  await mixer.audio.handleEvent({ play: 'chatSent' });
  assert.equal(mixer.voices.length, beforeSend + 1, 'sending and receiving do not suppress one another');
  assert.equal(mixer.voices.at(-1).destination, uiBus, 'outgoing chat uses the interface volume bus');
  assert.notEqual(mixer.voices.at(-1).buffer, receivedBuffer, 'sending uses a distinct recording');
  await mixer.audio.handleEvent({ play: 'chatSent' });
  assert.equal(mixer.voices.length, beforeSend + 1, 'rapid duplicate send cues are coalesced');
  for (const play of [
    'invalid', 'factoryPurchase', 'factoryDeploy',
    'lobbyPlayerJoined', 'lobbyPlayerLeft', 'matchMakingReady',
  ]) {
    const beforeCue = mixer.voices.length;
    await mixer.audio.handleEvent({ play });
    assert.equal(mixer.voices.length, beforeCue + 1, `${play} starts a voice`);
    assert.equal(mixer.voices.at(-1).destination, uiBus, `${play} uses the interface volume bus`);
  }
  await mixer.audio.handleEvent({ volumes: { ...mix, interface: 0 } });
  assert.equal(uiBus.gain.value, 0, 'zero interface volume silences chat notifications too');

  const app = boot();
  await app.audio.handleEvent(null);
  await app.audio.handleEvent({ play: 'affirm' });
  app.events.pointerdown({ isTrusted: false, pointerType: 'mouse' });
  assert.equal(app.contexts.length, 0, 'no audio context or queued playback before a gesture');
  app.audio.setVolume(0.2);
  await app.gesture();
  assert.equal(app.contexts.length, 1);
  assert.equal(app.contexts[0].master.gain.value, 0.2);
  assert.equal(app.voices.length, 0, 'unlocking must not play a click');
  await app.audio.handleEvent({ play: 'affirm' });
  assert.equal(app.voices.length, 1);
  assert.equal(app.voices[0].started, true);

  for (const [pointerType, release] of [
    ['touch', 'pointerup'],
    ['pen', 'pointerup'],
    ['touch', 'touchend'],
  ]) {
    const mobile = boot();
    mobile.events.pointerdown({ isTrusted: true, pointerType });
    mobile.events[release]({ isTrusted: false, pointerType });
    assert.equal(mobile.contexts.length, 0, 'wait for a trusted release');
    mobile.events[release]({ isTrusted: true, pointerType });
    await mobile.audio.handleEvent({ play: 'affirm' });
    assert.equal(mobile.voices.length, 1, `${pointerType} ${release} unlocks playback`);
  }

  const stalledResume = boot({ firstResumeStalls: true });
  const moving = { movement: [{ unitId: 'mobile-truck', sound: 'truck' }] };
  const touch = { isTrusted: true, pointerType: 'touch' };
  stalledResume.events.touchend(touch);
  const startingMovement = stalledResume.audio.handleEvent(moving);
  stalledResume.events.pointerup(touch);
  assert.equal(stalledResume.contexts[0].resumeAttempts, 2, 'a later tap retries a pending resume');
  await startingMovement;
  await stalledResume.audio.handleEvent({ play: 'affirm' });
  assert.equal(stalledResume.voices.length, 2, 'a successful retry releases pending movement and restores cues');
  assert.ok(stalledResume.voices.every(voice => voice.started));

  const timedOutResume = boot({ firstResumeStalls: true });
  timedOutResume.events.touchend(touch);
  let movementSettled = false;
  void timedOutResume.audio.handleEvent(moving).then(() => { movementSettled = true; });
  await new Promise(resolve => setTimeout(resolve, 250));
  assert.ok(movementSettled, 'a stalled resume releases pending movement after the playback deadline');
  assert.equal(timedOutResume.voices.length, 0);
  timedOutResume.events.pointerup(touch);
  await timedOutResume.audio.handleEvent(moving);
  assert.equal(timedOutResume.voices.length, 1, 'the next movement snapshot starts after audio recovers');

  const preloadedFiles = [
    'audio/ui-affirm-switch-v1.ogg',
    'audio/ui-cancel-switch-v1.ogg',
    'audio/ui-confirm-switch-v1.ogg',
    'audio/ui-invalid-buzzer-v1.ogg',
    'audio/factory-purchase-v1.ogg',
    'audio/factory-deploy-v1.ogg',
    'audio/chat-received-radio-v1.ogg',
    'audio/chat-sent-radio-v1.ogg',
    'audio/lobby-player-joined-pager-v1.ogg',
    'audio/lobby-player-left-scanner-v1.ogg',
    'audio/match-making-ready-v1.ogg',
    'audio/combat/indirect-fire-spotlight-v2.ogg',
    'audio/combat/field-gun-fire-01.ogg',
    'audio/combat/field-gun-fire-02.ogg',
    'audio/combat/field-gun-fire-03.ogg',
    'audio/combat/field-gun-fire-04.ogg',
    'audio/combat/field-gun-fire-05.ogg',
    'audio/combat/tank-fire-01.ogg',
    'audio/combat/tank-fire-02.ogg',
    'audio/combat/tank-fire-03.ogg',
    'audio/combat/tank-fire-04.ogg',
    'audio/combat/tank-fire-05.ogg',
    'audio/combat/impact-01.ogg',
    'audio/combat/impact-02.ogg',
    'audio/combat/impact-03.ogg',
    'audio/combat/impact-04.ogg',
    'audio/combat/impact-05.ogg',
    'audio/movement/collision-thud-v1.ogg',
    'audio/movement/truck-in-v1.ogg',
    'audio/movement/truck-out-v1.ogg',
    'audio/movement/truck-volvo-6s.ogg',
    'audio/movement/tank-monosfera-6s.ogg',
    'audio/movement/infantry-stib-2x.ogg',
    'audio/combat/infantry-fire-heavy-v1.ogg',
  ];
  assert.deepEqual(app.requests, preloadedFiles);
  for (const file of preloadedFiles) {
    const bytes = readFileSync(join('public', file));
    assert.equal(bytes.subarray(0, 4).toString(), 'OggS', `${file} is packaged as Ogg`);
  }
  assert.equal(app.contexts[0].decodes, preloadedFiles.length);

  const stalledAudio = boot({ firstLoadHangs: true });
  await stalledAudio.gesture();
  await stalledAudio.audio.handleEvent({ play: 'affirm' });
  assert.equal(stalledAudio.voices.length, 1, 'a hung audio download retries and restores playback');
  assert.equal(stalledAudio.requests.filter(path => path === 'audio/ui-affirm-switch-v1.ogg').length, 2);
  assert.equal(stalledAudio.errors.length, 0, 'successful recovery does not report a permanent failure');
  await app.audio.handleEvent({ play: 'affirm' });
  assert.equal(app.voices.length, 1, 'rapid duplicate requests are coalesced');
  for (let index = 0; index < 4; index++) {
    app.advance(50);
    await app.audio.handleEvent({ play: 'affirm' });
  }
  assert.equal(app.voices.length, 5);
  assert.equal(app.voices[0].stopped, true, 'voice limit replaces the oldest voice');
  assert.equal(app.contexts[0].decodes, preloadedFiles.length, 'decoded buffers are reused');
  app.voices[1].finish();
  assert.equal(app.voices[1].disconnected, true);
  app.audio.setVolume(0);
  assert.equal(app.contexts[0].master.gain.value, 0);
  assert.throws(() => app.audio.setVolume(-1), /between 0 and 1/);
  app.document.hidden = true;
  app.documentEvents.visibilitychange();
  assert.equal(app.voices.at(-1).stopped, true);
  app.advance(50);
  await app.audio.handleEvent({ play: 'affirm' });
  assert.equal(app.voices.length, 5);
  app.document.hidden = false;
  app.advance(50);
  await app.audio.handleEvent({ play: 'affirm' });
  app.events.pagehide();
  assert.equal(app.voices.at(-1).stopped, true);
  await app.gesture('keydown');
  assert.equal(app.contexts.length, 1, 'keyboard gestures reuse the same context');

  const cues = boot();
  await cues.gesture();
  const distinctCues = [
    'affirm', 'cancel', 'confirm', 'chatReceived', 'invalid',
    'factoryPurchase', 'factoryDeploy',
  ];
  for (const play of distinctCues) {
    await cues.audio.handleEvent({ play });
  }
  assert.equal(cues.voices.length, distinctCues.length, 'distinct cues do not suppress one another');
  assert.equal(new Set(cues.voices.map(voice => voice.buffer)).size, distinctCues.length, 'each cue has its own buffer');
  await cues.audio.handleEvent({ play: 'invalid' });
  assert.equal(cues.voices.length, distinctCues.length, 'rapid duplicate invalid cues produce one buzz');
  assert.equal(cues.warnings.length, 0);

  const muted = boot();
  await muted.audio.handleEvent({ muted: true });
  await muted.gesture();
  assert.equal(muted.contexts[0].master.gain.value, 0, 'muting before the first gesture starts silent');
  await muted.audio.handleEvent({ play: 'confirm' });
  await muted.audio.handleEvent({ play: 'invalid' });
  await muted.audio.handleEvent({ play: 'factoryPurchase' });
  await muted.audio.handleEvent({ play: 'factoryDeploy' });
  await muted.audio.handleEvent({ play: 'chatReceived' });
  await muted.audio.handleEvent({ play: 'chatSent' });
  await muted.audio.handleEvent({ play: 'lobbyPlayerJoined' });
  await muted.audio.handleEvent({ play: 'lobbyPlayerLeft' });
  await muted.audio.handleEvent({ play: 'matchMakingReady' });
  await muted.audio.handleEvent({ movement: [{ unitId: 'tank', sound: 'tank' }] });
  await muted.audio.handleEvent({ ambience: [{ environment: 'forest', pan: 0 }] });
  assert.equal(muted.voices.length, 0, 'muted pages discard all sound categories');
  muted.audio.setVolume(0.3);
  assert.equal(muted.contexts[0].master.gain.value, 0, 'volume changes cannot bypass mute');
  await muted.audio.handleEvent({ muted: false });
  assert.equal(muted.contexts[0].master.gain.value, 0.3, 'unmuting restores the previous volume');
  for (const play of ['confirm', 'chatReceived', 'tankFire', 'fieldGunFire', 'combatImpact']) {
    await muted.audio.handleEvent({ play });
  }
  await muted.audio.handleEvent({ movement: [{ unitId: 'tank', sound: 'tank' }] });
  await muted.audio.handleEvent({ ambience: [{ environment: 'forest', pan: 0 }] });
  assert.equal(muted.voices.length, 7);
  await muted.audio.handleEvent({ muted: true });
  assert.equal(muted.contexts[0].master.gain.value, 0);
  assert.ok(muted.voices.every(voice => voice.stopped), 'mute stops UI, weapons, impacts, movement and ambience immediately');
  muted.document.hidden = true;
  muted.documentEvents.visibilitychange();
  muted.document.hidden = false;
  await muted.gesture('keydown');
  await muted.audio.handleEvent({ play: 'affirm' });
  await muted.audio.handleEvent({ movement: [{ unitId: 'tank', sound: 'tank' }] });
  await muted.audio.handleEvent({ ambience: [{ environment: 'forest', pan: 0 }] });
  assert.equal(muted.voices.length, 7, 'returning to the page cannot bypass mute');
  await muted.audio.handleEvent({ muted: false });
  assert.equal(muted.voices.length, 7, 'unmuting does not replay discarded sounds');
  await muted.audio.handleEvent({ movement: [{ unitId: 'tank', sound: 'tank' }] });
  await muted.audio.handleEvent({ ambience: [{ environment: 'forest', pan: 0 }] });
  assert.equal(muted.voices.length, 9, 'fresh snapshots restore current loops after unmuting');
  assert.equal(muted.warnings.length, 0);

  const guns = boot();
  await guns.gesture();
  for (let index = 0; index < 6; index++) await guns.audio.handleEvent({ play: 'fieldGunFire' });
  assert.equal(guns.voices.length, 6, 'field gun shots overlap without UI coalescing');
  assert.equal(new Set(guns.voices.map(voice => voice.buffer)).size, 5);
  assert.equal(guns.voices[0].buffer, guns.voices[5].buffer);
  await guns.audio.handleEvent({ play: 'tankFire' });
  assert.notEqual(guns.voices[0].buffer, guns.voices[6].buffer, 'guns use distinct recordings from tanks');
  assert.equal(guns.warnings.length, 0);

  const impacts = boot();
  await impacts.gesture();
  for (let index = 0; index < 8; index++) await impacts.audio.handleEvent({ play: 'combatImpact' });
  assert.equal(impacts.voices.length, 8, 'simultaneous impacts are not coalesced');
  assert.equal(new Set(impacts.voices.map(voice => voice.buffer)).size, 5);
  assert.equal(impacts.voices[0].buffer, impacts.voices[5].buffer);
  await impacts.audio.handleEvent({ play: 'confirm' });
  await impacts.audio.handleEvent({ play: 'tankFire' });
  assert.equal(impacts.voices[0].stopped, true, 'impacts share the combat voice limit with firing');
  assert.equal(impacts.voices[8].stopped, false, 'impacts do not replace UI feedback');
  assert.equal(impacts.warnings.length, 0);

  const combat = boot();
  await combat.gesture();
  // Both four-tank formations can cross timestamps in one delayed frame.
  // Each shot must still play, with no UI coalescing or truncated combat tails.
  for (let index = 0; index < 8; index++) await combat.audio.handleEvent({ play: 'tankFire' });
  assert.equal(combat.voices.length, 8);
  assert.ok(combat.voices.every(voice => voice.started && !voice.stopped));
  assert.equal(new Set(combat.voices.map(voice => voice.buffer)).size, 5, 'all five firing variants are used');
  assert.equal(combat.voices[0].buffer, combat.voices[5].buffer, 'variants cycle deterministically');
  await combat.audio.handleEvent({ play: 'confirm' });
  assert.equal(combat.voices.length, 9);
  assert.ok(combat.voices.every(voice => !voice.stopped), 'UI and combat have independent voice limits');
  await combat.audio.handleEvent({ play: 'tankFire' });
  assert.equal(combat.voices[0].stopped, true, 'combat overflow only replaces an old combat voice');
  assert.equal(combat.voices[8].stopped, false, 'combat cannot replace UI feedback');
  combat.document.hidden = true;
  combat.documentEvents.visibilitychange();
  assert.ok(combat.voices.every(voice => voice.stopped), 'hiding stops both voice groups');

  const ambience = boot();
  const plains = { environment: 'plains', pan: -0.35 };
  const forest = { environment: 'forest', pan: 0.35 };
  const beach = { environment: 'beach', pan: 0 };
  await ambience.audio.handleEvent({ ambience: [plains] });
  assert.equal(ambience.contexts.length, 0, 'ambience cannot unlock the context');
  await ambience.gesture();
  assert.equal(ambience.requests.length, preloadedFiles.length, 'ambience loads only when the theater needs it');
  await ambience.audio.handleEvent({ ambience: [plains, forest] });
  assert.equal(ambience.voices.length, 2);
  assert.ok(ambience.voices.every(voice => voice.loop && voice.started));
  assert.deepEqual(ambience.panners.map(panner => panner.pan.value), [-0.35, 0.35]);
  assert.ok(ambience.voices.map(voice => voice.destination).every(gain => gain.gain.value === 0.65 / Math.sqrt(2)));
  assert.ok(ambience.voices.map(voice => voice.destination).every(gain => gain.gain.ramps[0].time === 0.35), 'opening fades in over 350ms');
  assert.equal(ambience.voices[0].destination.destination, ambience.panners[0]);
  assert.equal(ambience.panners[0].destination.destination, ambience.contexts[0].master, 'ambience respects master volume');
  await ambience.audio.handleEvent({ ambience: [plains, forest] });
  assert.equal(ambience.voices.length, 2, 'ordinary frames and map peeks retain the same loops');
  assert.equal(ambience.voices[0].destination.gain.ramps.length, 1, 'refreshing a snapshot does not restart the fade');
  await ambience.audio.handleEvent({ ambience: [plains, { environment: 'plains', pan: 0.35 }] });
  assert.equal(ambience.voices.length, 2, 'matching environments share one source');
  assert.equal(ambience.panners[0].pan.value, 0, 'a shared environment is centered');
  assert.equal(ambience.voices[0].destination.gain.value, 0.65, 'a single loop has the same total mix energy');
  assert.equal(ambience.voices[1].stopsAt, 0.35, 'scene changes fade removed environments');
  ambience.voices[1].finish();
  assert.equal(ambience.voices[1].destination.disconnected, true);
  assert.equal(ambience.panners[1].disconnected, true);
  await ambience.audio.handleEvent({ ambience: [beach] });
  assert.equal(ambience.voices.length, 3, 'building follow-ups can switch to one destination environment');
  assert.equal(ambience.voices[0].stopsAt, 0.35);
  await ambience.audio.handleEvent({ ambience: [] });
  assert.equal(ambience.voices[2].stopsAt, 0.35, 'leaving or pausing fades the final loop');
  await ambience.audio.handleEvent({ ambience: [plains, forest, beach] });
  const levels = ambience.gains.slice(-3).map(gain => gain.gain.value);
  assert.ok(Math.abs(levels.reduce((sum, gain) => sum + gain * gain, 0) - 0.65 ** 2) < 1e-12,
    'additional indirect-fire portraits preserve total ambience energy');
  for (let index = 0; index < 10; index++) await ambience.audio.handleEvent({ play: 'combatImpact' });
  assert.ok(ambience.voices.slice(3, 6).every(voice => !voice.stopped), 'combat voice limits cannot evict ambience');
  ambience.document.hidden = true;
  ambience.documentEvents.visibilitychange();
  assert.ok(ambience.voices.every(voice => voice.stopped), 'hidden pages immediately silence all ambience');
  ambience.document.hidden = false;
  await ambience.audio.handleEvent({ ambience: [beach] });
  assert.equal(ambience.voices.at(-1).started, true, 'the next theater snapshot restores ambience after hiding');
  ambience.events.pagehide();
  assert.equal(ambience.voices.at(-1).stopped, true);
  await ambience.audio.handleEvent({ ambience: [plains] });
  await ambience.audio.handleEvent({ muted: true });
  assert.equal(ambience.voices.at(-1).stopped, true, 'global mute stops ambience');
  const mutedVoiceCount = ambience.voices.length;
  await ambience.audio.handleEvent({ ambience: [forest] });
  assert.equal(ambience.voices.length, mutedVoiceCount, 'snapshots cannot restart muted ambience');
  await ambience.audio.handleEvent({ muted: false });
  await ambience.audio.handleEvent({ ambience: [forest] });
  assert.equal(ambience.voices.length, mutedVoiceCount + 1, 'unmuting restores only the current environment');
  await ambience.audio.handleEvent({ ambience: [] });
  assert.equal(ambience.warnings.length, 0);

  const invalidAmbience = boot();
  await invalidAmbience.gesture();
  for (const scenes of [null, [null], [{}], [{ environment: 'unknown', pan: 0 }],
    [{ ...plains, pan: Infinity }], [{ ...plains, pan: 2 }], [{ ...plains, extra: true }]]) {
    await invalidAmbience.audio.handleEvent({ ambience: scenes });
  }
  assert.equal(invalidAmbience.voices.length, 0);
  assert.equal(invalidAmbience.warnings.length, 1);

  for (const cancel of ['stop', 'hidden', 'pagehide', 'changed', 'muted']) {
    const pending = boot({ deferredLoad: true });
    await pending.gesture();
    const play = pending.audio.handleEvent({ ambience: [plains] });
    if (cancel === 'stop') await pending.audio.handleEvent({ ambience: [] });
    if (cancel === 'changed') {
      const newer = pending.audio.handleEvent({ ambience: [beach] });
      pending.release();
      await newer;
    }
    if (cancel === 'hidden') {
      pending.document.hidden = true;
      pending.documentEvents.visibilitychange();
      pending.document.hidden = false;
    }
    if (cancel === 'pagehide') pending.events.pagehide();
    if (cancel === 'muted') {
      await pending.audio.handleEvent({ muted: true });
      await pending.audio.handleEvent({ muted: false });
    }
    if (cancel !== 'changed') pending.release();
    await play;
    assert.equal(pending.voices.length, cancel === 'changed' ? 1 : 0, `pending ${cancel} ambience cannot start stale`);
  }

  const movement = boot();
  const truck = { unitId: 'truck-1', sound: 'truck' };
  const otherTruck = { unitId: 'truck-2', sound: 'truck' };
  const tank = { unitId: 'tank-1', sound: 'tank' };
  await movement.audio.handleEvent({ movement: [truck] });
  assert.equal(movement.voices.length, 0, 'movement obeys gesture gating');
  await movement.gesture();
  await movement.audio.handleEvent({ movement: [truck, otherTruck, tank] });
  assert.equal(movement.voices.length, 3, 'each vehicle has an independent looping source');
  assert.ok(movement.voices.every(voice => voice.started && voice.loop && voice.offset >= 0 && voice.offset < 6));
  assert.equal(new Set(movement.voices.map(voice => voice.offset)).size, 3, 'vehicles start at independent random offsets');
  assert.equal(movement.voices[0].buffer, movement.voices[1].buffer, 'trucks share decoded audio');
  assert.notEqual(movement.voices[0].buffer, movement.voices[2].buffer, 'tank uses its approved recording');
  await movement.audio.handleEvent({ movement: [truck, otherTruck, tank] });
  assert.equal(movement.voices.length, 3, 'repeated movement snapshots preserve sources across tiles');
  await movement.audio.handleEvent({ movement: [otherTruck, tank] });
  assert.equal(movement.voices[0].stopped, true, 'a stopped vehicle fades out independently');
  assert.equal(movement.voices[1].stopped, false);
  await movement.audio.handleEvent({ movement: [] });
  assert.ok(movement.voices.every(voice => voice.stopped), 'pause, dialogs and navigation stop all movement');
  await movement.audio.handleEvent({ movement: [truck] });
  assert.equal(movement.voices.length, 4, 'resuming creates a new source');
  assert.notEqual(movement.voices[0].offset, movement.voices[3].offset);
  movement.document.hidden = true;
  movement.documentEvents.visibilitychange();
  assert.ok(movement.voices.every(voice => voice.stopped));
  await movement.audio.handleEvent({ movement: [truck] });
  assert.equal(movement.voices.length, 4, 'hidden pages stay silent');
  movement.document.hidden = false;
  await movement.audio.handleEvent({ movement: [truck] });
  assert.equal(movement.voices.length, 5, 'fresh snapshots restore movement after tab return');
  movement.events.pagehide();
  assert.ok(movement.voices.every(voice => voice.stopped));
  for (const invalid of [null, {}, [truck, truck], [{ unitId: '', sound: 'truck' }], [{ unitId: '1', sound: 'toString' }]]) {
    await movement.audio.handleEvent({ movement: invalid });
  }
  assert.equal(movement.warnings.length, 1, 'malformed movement is bounded and does not throw');

  const infantry = { unitId: 'infantry-1', sound: 'infantry' };
  const fire = { unitId: 'infantry-1', elapsedMs: 0, remainingMs: 1920 };
  const firing = boot();
  await firing.audio.handleEvent({ infantryFire: [fire] });
  assert.equal(firing.voices.length, 0, 'firing requires an audio-unlocking gesture');
  await firing.gesture();
  await firing.audio.handleEvent({ infantryFire: [fire] });
  assert.equal(firing.voices[0].offset, 0);
  assert.equal(firing.voices[0].stopsAt, 1.92, 'firing stops at the animation deadline');
  assert.notEqual(firing.voices[0].loop, true, 'the approved burst plays once');
  assert.equal(firing.voices[0].destination.gain.ramps[0].value, 1, 'a single formation plays at the baked-in asset volume');
  firing.contexts[0].currentTime = 0.1;
  firing.advance(100);
  const progressedFire = { ...fire, elapsedMs: 100, remainingMs: 1820 };
  await firing.audio.handleEvent({ infantryFire: [progressedFire] });
  await firing.audio.handleEvent({ infantryFire: [progressedFire] });
  assert.equal(firing.voices.length, 1, 'ordinary frames and unrelated updates preserve the voice');
  await firing.audio.handleEvent({ infantryFire: [] });
  assertSeconds(firing.voices[0].stopsAt, 0.105, 'pause, map peeks and exit stop firing promptly');
  await firing.audio.handleEvent({ infantryFire: [progressedFire] });
  assert.equal(firing.voices[1].offset, 0.1, 'resume seeks to the animation position');
  assertSeconds(firing.voices[1].stopsAt, 1.92, 'resume does not extend the firing window');
  await firing.audio.handleEvent({ infantryFire: [{ ...fire, elapsedMs: 900, remainingMs: 1020 }] });
  assert.equal(firing.voices[2].offset, 0.9, 'long animation ticks correct audio drift');
  await firing.audio.handleEvent({ infantryFire: [{ ...fire, elapsedMs: 20, remainingMs: 1900 }] });
  assert.equal(firing.voices[3].offset, 0.02, 'rewinding starts a new voice at the earlier position');
  firing.voices[3].finish();
  await firing.audio.handleEvent({ infantryFire: [{ ...fire, elapsedMs: 20, remainingMs: 1900 }] });
  assert.equal(firing.voices.length, 4, 'an ended burst is not replayed by stale snapshots');
  await firing.audio.handleEvent({ infantryFire: [] });

  const reciprocalFire = boot();
  await reciprocalFire.gesture();
  await reciprocalFire.audio.handleEvent({ infantryFire: [
    { ...fire, elapsedMs: 45, remainingMs: 1875 },
    { ...fire, unitId: 'infantry-2' },
  ] });
  assert.deepEqual(reciprocalFire.voices.map(voice => voice.offset), [0.045, 0], 'return fire keeps its separate phase');
  assert.equal(reciprocalFire.voices[0].buffer, reciprocalFire.voices[1].buffer, 'formations share the approved decoded recording');
  assert.ok(reciprocalFire.voices.map(voice => voice.destination).every(gain => gain.gain.ramps[0].value === 1 / Math.sqrt(2)),
    'simultaneous formations normalize their mix without an extra volume boost');
  for (let index = 0; index < 10; index++) await reciprocalFire.audio.handleEvent({ play: 'combatImpact' });
  assert.equal(reciprocalFire.voices[0].stopsAt, 1.875, 'combat voice limits never evict sustained infantry fire');
  await reciprocalFire.audio.handleEvent({ muted: true });
  assert.equal(reciprocalFire.voices[0].stopsAt, 0, 'mute stops firing immediately');
  await reciprocalFire.audio.handleEvent({ muted: false });
  await reciprocalFire.audio.handleEvent({ infantryFire: [{ ...fire, elapsedMs: 600, remainingMs: 1320 }] });
  assert.equal(reciprocalFire.voices.at(-1).offset, 0.6, 'unmute resumes the current animation phase');
  reciprocalFire.document.hidden = true;
  reciprocalFire.documentEvents.visibilitychange();
  assert.equal(reciprocalFire.voices.at(-1).stopsAt, 0, 'hidden tabs stop infantry immediately');
  reciprocalFire.document.hidden = false;
  await reciprocalFire.audio.handleEvent({ infantryFire: [{ ...fire, elapsedMs: 800, remainingMs: 1120 }] });
  assert.equal(reciprocalFire.voices.at(-1).offset, 0.8);
  reciprocalFire.events.pagehide();
  assert.equal(reciprocalFire.voices.at(-1).stopsAt, 0, 'page exit stops infantry immediately');

  for (const cancel of ['stop', 'hidden', 'pagehide', 'muted', 'expired']) {
    const pending = boot({ deferredLoad: true });
    await pending.gesture();
    const play = pending.audio.handleEvent({ infantryFire: [fire] });
    if (cancel === 'stop') await pending.audio.handleEvent({ infantryFire: [] });
    if (cancel === 'hidden') {
      pending.document.hidden = true;
      pending.documentEvents.visibilitychange();
      pending.document.hidden = false;
    }
    if (cancel === 'pagehide') pending.events.pagehide();
    if (cancel === 'muted') {
      await pending.audio.handleEvent({ muted: true });
      await pending.audio.handleEvent({ muted: false });
    }
    if (cancel === 'expired') pending.advance(1921);
    pending.release();
    await play;
    assert.equal(pending.voices.length, 0, `pending infantry fire cancelled by ${cancel} cannot start late`);
  }
  const delayedFire = boot({ deferredLoad: true });
  await delayedFire.gesture();
  const delayedStart = delayedFire.audio.handleEvent({ infantryFire: [fire] });
  delayedFire.advance(100);
  await delayedFire.audio.handleEvent({ infantryFire: [progressedFire] });
  delayedFire.advance(50);
  delayedFire.release();
  await delayedStart;
  assert.equal(delayedFire.voices[0].offset, 0.15, 'decode completion uses the newest phase plus elapsed load time');
  assert.equal(delayedFire.voices[0].stopsAt, 1.77, 'decode latency consumes the remaining window');
  for (const timing of [{ elapsedMs: -1 }, { elapsedMs: NaN }, { remainingMs: 0 }, { remainingMs: Infinity }]) {
    await firing.audio.handleEvent({ infantryFire: [{ ...fire, ...timing }] });
  }
  assert.equal(firing.errors.length, 1, 'invalid firing timing reports once without throwing');
  assert.equal(firing.errors[0].operation, 'invalid infantry fire');
  const infantryManifest = JSON.parse(readFileSync('public/audio/combat/infantry-fire-sources.json', 'utf8'));
  const infantryBytes = readFileSync(`public/audio/combat/${infantryManifest.file}`);
  assert.equal(infantryBytes.subarray(0, 4).toString(), 'OggS');
  assert.equal(createHash('sha256').update(infantryBytes).digest('hex'), infantryManifest.sha256);
  assert.equal(infantryManifest.durationSeconds, 1.92);
  assert.ok(infantryManifest.sourceRecordings.every(recording => recording.license === 'CC0-1.0'));
  const marching = boot();
  await marching.gesture();
  await marching.audio.handleEvent({ movement: [infantry, truck] });
  assert.equal(marching.voices.length, 2, 'infantry and vehicles move together');
  assert.notEqual(marching.voices[0].buffer, marching.voices[1].buffer, 'infantry uses its own recording');
  await marching.audio.handleEvent({ movement: [infantry, truck] });
  assert.equal(marching.voices.length, 2, 'marching continues across movement snapshots');
  await marching.audio.handleEvent({ movement: [truck] });
  assert.equal(marching.voices[0].stopsAt, 0.02, 'infantry stops with the shared movement fade');
  assert.equal(marching.voices[1].stopped, false, 'stopping infantry keeps the truck running');
  await marching.audio.handleEvent({ movement: [infantry] });
  marching.document.hidden = true;
  marching.documentEvents.visibilitychange();
  assert.ok(marching.voices.every(voice => voice.stopped), 'hiding silences marching');
  assert.equal(marching.warnings.length, 0);

  for (const unit of [truck, infantry]) {
  for (const cancel of ['stop', 'hidden', 'pagehide', 'muted']) {
      const pending = boot({ deferredLoad: true });
      await pending.gesture();
      const play = pending.audio.handleEvent({ movement: [unit] });
      await pending.audio.handleEvent({ movement: [unit] });
      if (cancel === 'stop') await pending.audio.handleEvent({ movement: [] });
      if (cancel === 'hidden') {
        pending.document.hidden = true;
        pending.documentEvents.visibilitychange();
        pending.document.hidden = false;
      }
      if (cancel === 'pagehide') pending.events.pagehide();
    if (cancel === 'muted') {
      await pending.audio.handleEvent({ muted: true });
      await pending.audio.handleEvent({ muted: false });
    }
      pending.release();
      await play;
      assert.equal(pending.voices.length, 0, `pending movement cancelled by ${cancel} cannot start late`);
    }
  }

  for (const bad of [undefined, [], {}, { muted: 'true' }, { muted: true, extra: true }, { play: 3 }, { play: 'unknown' }, { play: 'toString' }, { play: 'affirm', extra: true }]) {
    await app.audio.handleEvent(bad);
  }
  assert.equal(app.warnings.length, 1, 'malformed events report once without throwing');
  assert.deepEqual(app.errors, [{ operation: 'invalid event', details: 'undefined' }],
    'repeated failures reach Elm only once per operation');

  const invalidMovement = boot();
  await invalidMovement.audio.handleEvent({ movement: [{ unitId: 'tank', sound: 'unknown' }] });
  assert.deepEqual(invalidMovement.errors, [{
    operation: 'invalid movement', details: '[{"unitId":"tank","sound":"unknown"}]',
  }], 'invalid payloads retain their contents as text');
  const circular = {};
  circular.self = circular;
  const circularAmbience = boot();
  await circularAmbience.audio.handleEvent({ ambience: circular });
  assert.equal(typeof circularAmbience.errors[0].details, 'string', 'unserializable payloads still report');

  for (const options of [{ loadFails: true }, { decodeFails: true }, { resumeFails: true }]) {
    const broken = boot(options);
    await broken.gesture();
    await broken.audio.handleEvent({ play: 'affirm' });
    assert.equal(broken.voices.length, 0);
    assert.ok(broken.warnings.length > 0, 'audio failures are reported');
    assert.equal(broken.errors.length, broken.warnings.length, 'warnings also reach the error callback');
    assert.ok(broken.errors.some(failure => /Error: (request failed|invalid audio|resume denied)/.test(failure.details)),
      'native error details survive the port boundary');
  }
  const unavailableEvents = {};
  const unavailableWarnings = [];
  const unavailable = { AbortController, setTimeout, clearTimeout, document: { hidden: false, addEventListener() {} },
    addEventListener(name, handler) { unavailableEvents[name] = handler; },
    console: { warn(...args) { unavailableWarnings.push(args); } } };
  vm.createContext(unavailable);
  vm.runInContext(source + '\nthis.audio = createAudioManager();', unavailable);
  await unavailable.audio.handleEvent({ play: 'affirm' });
  unavailableEvents.pointerdown({ isTrusted: true, pointerType: 'mouse' });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(unavailableWarnings.length, 1, 'unsupported browsers keep working and report the missing API');

  for (const cancel of ['hidden', 'pagehide', 'expired', 'muted']) {
    for (const cue of ['affirm', 'tankFire', 'fieldGunFire', 'combatImpact']) {
      const pending = boot({ deferredLoad: true });
      await pending.gesture();
      const play = pending.audio.handleEvent({ play: cue });
      if (cancel === 'hidden') {
        pending.document.hidden = true;
        pending.documentEvents.visibilitychange();
        pending.document.hidden = false;
      } else if (cancel === 'muted') {
        await pending.audio.handleEvent({ muted: true });
        await pending.audio.handleEvent({ muted: false });
      } else if (cancel === 'pagehide') pending.events.pagehide();
      else pending.advance(251);
      pending.release();
      await play;
      assert.equal(pending.voices.length, 0, `pending ${cancel} sound must not start`);
    }
  }
  console.log('Audio gesture gating, caching, playback, volume, voice limits, cancellation and failure handling passed.');
  await checkElmErrors();
}

async function checkElmErrors() {
  const directory = mkdtempSync(join(tmpdir(), 'fightlines-audio-errors-'));
  try {
    const output = join(directory, 'checks.js');
    execFileSync('elm', ['make', 'src/Checks/AudioError.elm', `--output=${output}`], { stdio: 'inherit' });
    // Browser.application supplies the navigation key needed by shared state.
    global.window = { addEventListener() {}, navigator: { userAgent: 'audio-error-checks' } };
    global.document = {
      location: { href: 'http://localhost/' }, title: 'audio error checks',
      body: { nodeType: 1, tagName: 'BODY', attributes: [], childNodes: [] },
      createTextNode: text => ({ nodeType: 3, textContent: text }),
    };
    const { Elm } = require(output);
    const app = Elm.Checks.AudioError.init({ flags: null });
    function send(type, payload) {
      return new Promise(resolve => {
        function received(errors) {
          app.ports.diagnostics.unsubscribe(received);
          resolve(errors);
        }
        app.ports.diagnostics.subscribe(received);
        app.ports.fromJs.send({ type, payload });
      });
    }
    const failure = { operation: 'moving tank', details: 'Error: decode failed\n  at load' };
    const first = await send('audio error', failure);
    assert.deepEqual(first, [{ title: 'audio moving tank', details: failure.details }]);
    assert.deepEqual(await send('local storage changed', {}), first, 'storage updates preserve audio history');
    const next = await send('audio error', { operation: 'ambience forest', details: 'request failed (404)' });
    assert.deepEqual(next, [{ title: 'audio ambience forest', details: 'request failed (404)' }, ...first]);
    const invalid = await send('audio error', { operation: 'broken', details: 42 });
    assert.equal(invalid[0].title, 'javascript message failed', 'malformed errors use the port decoder diagnostic');
    assert.deepEqual(invalid.slice(1), next, 'malformed errors preserve earlier history');
    console.log('Audio error port decoding, dev panel details, history ordering, and malformed payload handling passed.');
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
