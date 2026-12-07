import { render } from '@solidjs/testing-library';
import { describe, expect, it } from 'vitest';
import { EntityHero } from './EntityHero';

describe('EntityHero', () => {
  it('builds its credit and its commands once', () => {
    // A second, hidden copy of the options control used to poll the download
    // status beside the one on screen.
    let made = 0;
    const Probe = (props: { name: string }) => { made++; return <button type="button">{props.name}</button>; };
    const view = render(() => <EntityHero name="Ashes" back={() => {}} backLabel="Back" art={<span />}
      credit={<Probe name="Credit" />} actions={<><Probe name="Play" /><Probe name="Options" /></>} />);
    expect(made).toBe(3);
    expect(view.getAllByRole('button', { name: /Credit|Play|Options/ })).toHaveLength(3);
  });
});
