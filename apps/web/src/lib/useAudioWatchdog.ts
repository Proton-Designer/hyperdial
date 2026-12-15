import { useCallback, useEffect, useRef, useState } from 'react';
import {
  createAudioWatchdog,
  type AudioProblem,
  type AudioSnapshot,
  type AudioWatchdog,
} from './audioHealth';

/** How often the audio is looked at while a session or call is live. A background tab may stretch this (browsers
 *  throttle timers), which is why coming back to the tab also triggers an immediate check. */
export const AUDIO_CHECK_INTERVAL_MS = 4000;

interface Options {
  /** True while a session or call is live and the audio matters. */
  enabled: boolean;
  getSnapshot: () => AudioSnapshot;
  playRemote: () => Promise<boolean>;
  /** The one automatic recovery (the Dialer's reconnectAudio). */
  rejoin: (problem: AudioProblem) => Promise<void>;
}

/** Runs the audio watchdog (lib/audioHealth.ts) on a timer and whenever the tab returns, the window is focused or the
 *  network comes back. `problem` is what the UI shows; `checkNow` is for the manual button. */
export function useAudioWatchdog({ enabled, getSnapshot, playRemote, rejoin }: Options) {
  const [problem, setProblem] = useState<AudioProblem | null>(null);
  const latest = useRef({ getSnapshot, playRemote, rejoin });
  latest.current = { getSnapshot, playRemote, rejoin };
  const dogRef = useRef<AudioWatchdog | null>(null);

  useEffect(() => {
    const dog = createAudioWatchdog({
      snapshot: () => latest.current.getSnapshot(),
      playRemote: () => latest.current.playRemote(),
      rejoin: (p) => latest.current.rejoin(p),
      onStatus: setProblem,
    });
    dogRef.current = dog;
    return () => {
      dog.reset();
      dogRef.current = null;
    };
  }, []);

  useEffect(() => {
    const dog = dogRef.current;
    if (!dog) return;
    if (!enabled) {
      dog.reset();
      return;
    }
    const run = (immediate: boolean) => void dog.tick({ immediate }).catch(() => {});
    const id = window.setInterval(() => run(false), AUDIO_CHECK_INTERVAL_MS);
    const onVisible = () => {
      if (document.visibilityState === 'visible') run(true);
    };
    const onBack = () => run(true);
    document.addEventListener('visibilitychange', onVisible);
    window.addEventListener('focus', onBack);
    window.addEventListener('online', onBack);
    window.addEventListener('pageshow', onBack);
    return () => {
      window.clearInterval(id);
      document.removeEventListener('visibilitychange', onVisible);
      window.removeEventListener('focus', onBack);
      window.removeEventListener('online', onBack);
      window.removeEventListener('pageshow', onBack);
    };
  }, [enabled]);

  const checkNow = useCallback(() => dogRef.current?.tick({ immediate: true }), []);
  return { problem, checkNow };
}
