import { render } from '@solidjs/testing-library';
import { describe, expect, it } from 'vitest';
import { Section } from './Section';

describe('Section', () => {
  it('builds its command and icon once', () => {
    // A slot read twice — once to test it, once to draw it — builds a second,
    // hidden copy whose effects run for the life of the page.
    let made = 0;
    const Probe = () => { made++; return <button type="button">See all</button>; };
    const view = render(() => <Section title="Albums" icon={<Probe />} action={<Probe />}><p>cards</p></Section>);
    expect(made).toBe(2);
    expect(view.getAllByRole('button')).toHaveLength(2);
  });
});
