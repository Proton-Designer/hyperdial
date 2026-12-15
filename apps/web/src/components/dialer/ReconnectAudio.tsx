import { Headphones, HeadphoneOff } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { audioProblemText, type AudioProblem } from '@/lib/audioHealth';

interface ButtonProps {
  onReconnect: () => void;
  busy: boolean;
  /** `lost` makes it the primary action (something is wrong); otherwise it is a quiet secondary control. */
  lost?: boolean;
  className?: string;
  size?: 'sm' | 'md';
}

/** One-click "Reconnect audio": put in the session bar, the disposition screen and the after-call card, so a rep who
 *  hears nothing never has to restart the app. */
export function ReconnectAudioButton({
  onReconnect,
  busy,
  lost = false,
  className,
  size = 'sm',
}: ButtonProps) {
  return (
    <Button
      type="button"
      variant={lost ? 'primary' : 'fe-secondary'}
      size={size}
      className={className}
      onClick={onReconnect}
      disabled={busy}
      title="Hear nothing? This re-joins your line. The person on the call is not hung up on."
    >
      <Headphones className="w-4 h-4" />
      {busy ? 'Reconnecting audio…' : 'Reconnect audio'}
    </Button>
  );
}

/** A thin bar shown for the whole time a session or call is live: the audio state at a glance plus the button, so
 *  the control is always one click away -- not only after the server has noticed the line dropped. */
export function SessionAudioBar({
  problem,
  busy,
  onReconnect,
}: {
  problem: AudioProblem | null;
  busy: boolean;
  onReconnect: () => void;
}) {
  const lost = problem !== null;
  return (
    <div
      role="status"
      className={
        'max-w-3xl mx-auto mb-3 flex flex-wrap items-center gap-3 rounded-app-md border px-3 py-2 text-meta ' +
        (lost
          ? 'bg-danger-soft border-danger/30 text-danger'
          : 'bg-surface-1 border-border-subtle text-text-secondary')
      }
    >
      {lost ? (
        <HeadphoneOff className="w-4 h-4 shrink-0" />
      ) : (
        <Headphones className="w-4 h-4 shrink-0" />
      )}
      <span className="min-w-0 flex-1">
        {lost
          ? `${audioProblemText(problem)} Reconnect to hear the call again.`
          : 'Audio connected'}
      </span>
      <ReconnectAudioButton onReconnect={onReconnect} busy={busy} lost={lost} />
    </div>
  );
}
