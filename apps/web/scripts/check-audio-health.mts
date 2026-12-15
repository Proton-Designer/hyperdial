// Reconnect-audio fix: tests for the browser-side audio judgement and the automatic recovery.
// Run: npm run check:audio --workspace apps/web (Node 22.6+, no extra packages).
import assert from 'node:assert/strict';
import {
  createAudioWatchdog,
  evaluateAudio,
  isSoftProblem,
  type AudioProblem,
  type AudioSnapshot,
} from '../src/lib/audioHealth.ts';

const healthy = (): AudioSnapshot => ({
  inCall: true,
  socketOpen: true,
  element: { hasStream: true, paused: false },
  tracks: [{ readyState: 'live' }, { readyState: 'live' }],
  peerState: 'connected',
});

let passed = 0;
async function test(name: string, fn: () => void | Promise<void>) {
  try {
    await fn();
    passed += 1;
  } catch (e) {
    console.error(`FAIL: ${name}`);
    throw e;
  }
}

// ---- evaluateAudio -------------------------------------------------------------------------------------------
await test('healthy audio is no problem', () => assert.equal(evaluateAudio(healthy()), null));
await test('no call, nothing to judge (even with a dead socket)', () =>
  assert.equal(evaluateAudio({ ...healthy(), inCall: false, socketOpen: false }), null));
await test('socket closed', () =>
  assert.equal(evaluateAudio({ ...healthy(), socketOpen: false }), 'socket_closed'));
await test('socket state not known yet is not a problem', () =>
  assert.equal(evaluateAudio({ ...healthy(), socketOpen: null }), null));
await test('peer failed / closed', () => {
  assert.equal(evaluateAudio({ ...healthy(), peerState: 'failed' }), 'peer_failed');
  assert.equal(evaluateAudio({ ...healthy(), peerState: 'closed' }), 'peer_failed');
});
await test('peer disconnected is only a blip, not a problem on its own', () =>
  assert.equal(evaluateAudio({ ...healthy(), peerState: 'disconnected' }), null));
await test('an ended track', () =>
  assert.equal(
    evaluateAudio({ ...healthy(), tracks: [{ readyState: 'live' }, { readyState: 'ended' }] }),
    'track_ended'
  ));
await test('a paused element that has a stream', () =>
  assert.equal(
    evaluateAudio({ ...healthy(), element: { hasStream: true, paused: true } }),
    'element_paused'
  ));
await test('a paused element with no stream yet is fine', () =>
  assert.equal(evaluateAudio({ ...healthy(), element: { hasStream: false, paused: true } }), null));
await test('a missing element is not judged', () =>
  assert.equal(evaluateAudio({ ...healthy(), element: null }), null));
await test('priority: socket beats peer beats track beats element', () => {
  const all: AudioSnapshot = {
    inCall: true,
    socketOpen: false,
    element: { hasStream: true, paused: true },
    tracks: [{ readyState: 'ended' }],
    peerState: 'failed',
  };
  assert.equal(evaluateAudio(all), 'socket_closed');
  assert.equal(evaluateAudio({ ...all, socketOpen: true }), 'peer_failed');
  assert.equal(evaluateAudio({ ...all, socketOpen: true, peerState: 'connected' }), 'track_ended');
  assert.equal(
    evaluateAudio({ ...all, socketOpen: true, peerState: 'connected', tracks: [] }),
    'element_paused'
  );
});
await test('only a paused element is a soft problem', () => {
  const problems: AudioProblem[] = [
    'socket_closed',
    'peer_failed',
    'track_ended',
    'element_paused',
  ];
  assert.deepEqual(problems.filter(isSoftProblem), ['element_paused']);
});

// ---- createAudioWatchdog -------------------------------------------------------------------------------------
function rig(initial: AudioSnapshot, playResult = false) {
  const state = { snap: initial, play: playResult };
  const log = { plays: 0, rejoins: [] as AudioProblem[], statuses: [] as (AudioProblem | null)[] };
  const dog = createAudioWatchdog({
    snapshot: () => state.snap,
    playRemote: async () => {
      log.plays += 1;
      return state.play;
    },
    rejoin: async (p) => {
      log.rejoins.push(p);
    },
    onStatus: (p) => log.statuses.push(p),
  });
  return { state, log, dog };
}

await test('healthy: does nothing', async () => {
  const { log, dog } = rig(healthy());
  await dog.tick();
  await dog.tick();
  assert.equal(log.plays, 0);
  assert.equal(log.rejoins.length, 0);
  assert.deepEqual(log.statuses, []);
});

await test('a dead socket is acted on at once, with one automatic rejoin', async () => {
  const { log, dog } = rig({ ...healthy(), socketOpen: false });
  await dog.tick();
  assert.deepEqual(log.rejoins, ['socket_closed']);
  assert.deepEqual(log.statuses, ['socket_closed']);
});

await test('only one automatic rejoin per episode, however many checks follow', async () => {
  const { log, dog } = rig({ ...healthy(), peerState: 'failed' });
  for (let i = 0; i < 6; i++) await dog.tick();
  assert.equal(log.rejoins.length, 1);
});

await test('a paused element needs two checks in a row before anything happens', async () => {
  const { log, dog } = rig({ ...healthy(), element: { hasStream: true, paused: true } }, true);
  await dog.tick();
  assert.equal(log.plays, 0);
  assert.deepEqual(log.statuses, []);
  await dog.tick();
  assert.equal(log.plays, 1);
  assert.equal(log.rejoins.length, 0, 'replay worked, so no rejoin');
});

await test('a one-tick blip is forgotten', async () => {
  const { state, log, dog } = rig({ ...healthy(), element: { hasStream: true, paused: true } });
  await dog.tick();
  state.snap = healthy();
  await dog.tick();
  state.snap = { ...healthy(), element: { hasStream: true, paused: true } };
  await dog.tick();
  assert.equal(log.plays, 0);
  assert.equal(log.rejoins.length, 0);
});

await test('replay fails: falls through to the one automatic rejoin', async () => {
  const { log, dog } = rig({ ...healthy(), element: { hasStream: true, paused: true } }, false);
  await dog.tick();
  await dog.tick();
  assert.equal(log.plays, 1);
  assert.deepEqual(log.rejoins, ['element_paused']);
  await dog.tick();
  await dog.tick();
  assert.equal(log.plays, 1, 'replay is tried once per episode');
  assert.equal(log.rejoins.length, 1);
});

await test('immediate (tab came back) skips the two-in-a-row wait', async () => {
  const { log, dog } = rig({ ...healthy(), element: { hasStream: true, paused: true } }, true);
  await dog.tick({ immediate: true });
  assert.equal(log.plays, 1);
});

await test('a track that ended is re-joined, not replayed', async () => {
  const { log, dog } = rig({ ...healthy(), tracks: [{ readyState: 'ended' }] });
  await dog.tick();
  await dog.tick();
  assert.equal(log.plays, 0);
  assert.deepEqual(log.rejoins, ['track_ended']);
});

await test('recovery re-arms the automatic try for the next drop', async () => {
  const { state, log, dog } = rig({ ...healthy(), socketOpen: false });
  await dog.tick();
  assert.equal(log.rejoins.length, 1);
  state.snap = healthy();
  await dog.tick();
  assert.deepEqual(log.statuses, ['socket_closed', null]);
  state.snap = { ...healthy(), peerState: 'failed' };
  await dog.tick();
  assert.equal(log.rejoins.length, 2);
});

await test('reset clears the episode and tells the UI', async () => {
  const { log, dog } = rig({ ...healthy(), socketOpen: false });
  await dog.tick();
  dog.reset();
  assert.deepEqual(log.statuses, ['socket_closed', null]);
  await dog.tick();
  assert.equal(log.rejoins.length, 2, 'a fresh episode may try again');
});

await test('overlapping checks do not double-fire', async () => {
  let release: () => void = () => {};
  const gate = new Promise<void>((r) => (release = r));
  let rejoins = 0;
  const dog = createAudioWatchdog({
    snapshot: () => ({ ...healthy(), socketOpen: false }),
    playRemote: async () => false,
    rejoin: async () => {
      rejoins += 1;
      await gate;
    },
  });
  const first = dog.tick();
  const second = dog.tick();
  release();
  await Promise.all([first, second]);
  assert.equal(rejoins, 1);
});

console.log(`audio health: ${passed} checks passed`);
