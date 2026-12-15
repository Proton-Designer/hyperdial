// Reconnect-audio fix (Rayan's voicemail, Dec 15 2026): when the browser loses the call audio while the tab is in
// the background, nothing noticed -- the server still thought the agent leg was up, so no "Reconnect" was ever
// offered. This file is the browser-side judgement, kept free of React and DOM types so a plain Node script can test it
// (apps/web/scripts/check-audio-health.mts).

export type PeerState = 'new' | 'connecting' | 'connected' | 'disconnected' | 'failed' | 'closed';

/** What the browser can see about the agent's audio right now. Built by useTelnyxCall.getAudioSnapshot(). */
export interface AudioSnapshot {
  /** The agent leg is supposed to be carrying audio (a session leg or a call is connected). */
  inCall: boolean;
  /** The Telnyx signalling WebSocket: true open, false closed/errored, null not known yet. */
  socketOpen: boolean | null;
  /** The hidden <audio> that plays the other side; null when the element does not exist. */
  element: { hasStream: boolean; paused: boolean } | null;
  /** Audio tracks of the call (remote and microphone). */
  tracks: { readyState: 'live' | 'ended' }[];
  /** RTCPeerConnection.connectionState of the call, null when unknown. */
  peerState: PeerState | null;
}

export type AudioProblem = 'socket_closed' | 'peer_failed' | 'track_ended' | 'element_paused';

/** Null means the audio looks healthy (or there is no call to judge). */
export function evaluateAudio(s: AudioSnapshot): AudioProblem | null {
  if (!s.inCall) return null;
  if (s.socketOpen === false) return 'socket_closed';
  if (s.peerState === 'failed' || s.peerState === 'closed') return 'peer_failed';
  if (s.tracks.some((t) => t.readyState === 'ended')) return 'track_ended';
  if (s.element && s.element.hasStream && s.element.paused) return 'element_paused';
  return null;
}

/** Plain-words reason shown next to the button when the browser has noticed the audio is gone. */
export function audioProblemText(problem: AudioProblem): string {
  switch (problem) {
    case 'socket_closed':
      return 'Your phone line lost its connection.';
    case 'peer_failed':
    case 'track_ended':
      return 'The call audio stopped.';
    case 'element_paused':
      return 'The browser paused the call audio.';
  }
}

/** Problems a click on "play" can fix on its own; the rest need the line re-joined. */
export function isSoftProblem(p: AudioProblem): boolean {
  return p === 'element_paused';
}

/** Problems that are certain the moment they are seen. A paused element or an ended track can be a one-tick blip
 *  (a call changing over), so those must be seen on two checks in a row first. */
function isImmediate(p: AudioProblem): boolean {
  return p === 'socket_closed' || p === 'peer_failed';
}

export interface AudioWatchdogDeps {
  snapshot: () => AudioSnapshot;
  /** Try to start the remote audio again; resolves true when it plays. */
  playRemote: () => Promise<boolean>;
  /** Re-join the line: re-open the socket if needed, then re-establish the agent leg. Used for the one automatic try. */
  rejoin: (problem: AudioProblem) => Promise<void>;
  /** Called whenever the judged state changes ('ok' or the problem), for the UI. */
  onStatus?: (problem: AudioProblem | null) => void;
}

export interface AudioWatchdog {
  /** One check. `immediate` (tab came back to the front, network came back) skips the two-in-a-row wait. */
  tick: (opts?: { immediate?: boolean }) => Promise<void>;
  /** Forget everything; call when the session/call this watched is over. */
  reset: () => void;
}

/**
 * The automatic part. Per episode of trouble (from the first bad check until the audio has been seen healthy again):
 *   1. a paused element is replayed once (cheap, usually enough after the tab returns);
 *   2. otherwise, or if that did not help, the line is re-joined exactly once automatically;
 *   3. after that it only reports -- the Reconnect audio button is the way to try again.
 * A healthy check ends the episode and re-arms the one automatic try for the next drop.
 */
export function createAudioWatchdog(deps: AudioWatchdogDeps): AudioWatchdog {
  let badStreak = 0;
  let playTried = false;
  let autoTried = false;
  let busy = false;
  let last: AudioProblem | null = null;

  const emit = (p: AudioProblem | null) => {
    if (p === last) return;
    last = p;
    deps.onStatus?.(p);
  };

  const tick = async (opts?: { immediate?: boolean }) => {
    if (busy) return;
    busy = true;
    try {
      const problem = evaluateAudio(deps.snapshot());
      if (!problem) {
        badStreak = 0;
        playTried = false;
        autoTried = false;
        emit(null);
        return;
      }
      badStreak += 1;
      if (!opts?.immediate && !isImmediate(problem) && badStreak < 2) return;
      emit(problem);
      if (isSoftProblem(problem) && !playTried) {
        playTried = true;
        if (await deps.playRemote()) return;
      }
      if (!autoTried) {
        autoTried = true;
        await deps.rejoin(problem);
      }
    } finally {
      busy = false;
    }
  };

  const reset = () => {
    badStreak = 0;
    playTried = false;
    autoTried = false;
    busy = false;
    emit(null);
  };

  return { tick, reset };
}
