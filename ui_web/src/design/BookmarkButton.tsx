import { IconAction } from './ActionButton';
import { PinIcon } from './icons';

export interface BookmarkButtonProps {
  saved: boolean;
  /** What pressing it does, in the product's words: save, or remove. */
  labels: { save: string; remove: string };
  busy?: boolean;
  disabled?: boolean;
  onToggle: () => void;
}

/**
 * The bookmark among an entity page's commands: a pin, filled once the thing
 * is kept. Soundsible's artists and albums and Classic's works, composers
 * and performers are kept with it; what plays (a song, a recording) is kept
 * with `HoldingButton` instead.
 */
export function BookmarkButton(props: BookmarkButtonProps) {
  return (
    <IconAction
      label={props.saved ? props.labels.remove : props.labels.save}
      aria-pressed={props.saved}
      aria-busy={props.busy || undefined}
      disabled={props.disabled}
      onClick={() => props.onToggle()}
    >
      <PinIcon size={18} filled={props.saved} />
    </IconAction>
  );
}
