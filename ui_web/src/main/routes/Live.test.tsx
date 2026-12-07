import { fireEvent, render, screen } from '@solidjs/testing-library';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { InShell } from '../../shell/AppBar.harness';

const community = vi.hoisted(() => ({
  config: {
    enabled: true,
    source: 'official',
    state: 'available',
    api_url: 'https://relay.test',
    secure_url: 'https://station.tail.test',
  },
  error: null as string | null,
  host: null as Record<string, unknown> | null,
  publisherState: 'idle',
  program: null as Record<string, unknown> | null,
  sessions: [] as Array<Record<string, unknown>>,
  secure: true,
  end: vi.fn(),
  retry: vi.fn(),
  init: vi.fn(),
  create: vi.fn(),
  rename: vi.fn(),
}));

const stores = vi.hoisted(() => ({ publishSession: vi.fn(), togglePlay: vi.fn() }));
vi.mock('../../stores', () => ({
  state: { playback: { isPlaying: false } },
  actions: { togglePlay: stores.togglePlay, publishSession: stores.publishSession },
}));
vi.mock('../../lib/session', () => ({
  user: () => ({ display_name: 'Local DJ' }),
}));
vi.mock('../components/LiveRoomPanel', () => ({
  LiveRoomPanel: () => <div>{String(community.host?.listener_count ?? 0)} listeners</div>,
}));
vi.mock('../lib/community', () => ({
  communityConfig: () => community.config,
  communityError: () => community.error,
  createHostSession: community.create,
  endHostSession: community.end,
  hostSession: () => community.host,
  initCommunity: community.init,
  joinedSession: () => null,
  joinLiveSession: vi.fn(),
  leaveLiveSession: vi.fn(),
  listenerState: () => 'idle',
  listenerStream: () => null,
  liveMediaSecure: () => community.secure,
  liveProgram: () => community.program,
  liveMessages: () => [],
  liveRoomLink: (id: string) => `https://hub.test/live/?session=${id}`,
  liveSessions: () => community.sessions,
  publisherConnected: () => community.publisherState === 'connected',
  publisherState: () => community.publisherState,
  refreshLiveSessions: vi.fn(),
  retryCommunity: community.retry,
  retryHostPublisher: vi.fn(),
  retryListening: vi.fn(),
  sendChatMessage: vi.fn(),
  startListening: vi.fn(),
  updateHostTitle: community.rename,
}));

import Live from './Live';

beforeEach(() => {
  community.config = {
    enabled: true,
    source: 'official',
    state: 'available',
    api_url: 'https://relay.test',
    secure_url: 'https://station.tail.test',
  };
  community.error = null;
  community.host = null;
  community.publisherState = 'idle';
  community.program = null;
  community.sessions = [];
  community.secure = true;
  community.end.mockReset();
  community.retry.mockReset();
  community.init.mockReset();
  community.create.mockReset().mockResolvedValue({});
  community.rename.mockReset().mockResolvedValue(undefined);
  stores.publishSession.mockReset();
  window.history.replaceState(null, '', '/player/');
});

describe('Live operational UI', () => {
  it('enables broadcasting with the official service and creates a room', async () => {
    render(() => <InShell><Live /></InShell>);
    const button = screen.getByRole('button', { name: 'Go live' });

    expect(button).toBeEnabled();
    await fireEvent.click(button);
    expect(community.create).toHaveBeenCalledWith('Session by Local DJ');
  });

  it('shows capacity with a manual retry', async () => {
    community.error = 'capacity';
    render(() => <InShell><Live /></InShell>);

    expect(screen.getByText('The live directory is currently at capacity.')).toBeVisible();
    await fireEvent.click(screen.getByRole('button', { name: 'Retry' }));
    expect(community.retry).toHaveBeenCalledOnce();
  });

  it('shows audio recovery and lets the DJ end the broadcast', async () => {
    community.host = {
      id: 'session-test',
      title: 'Saturday',
      listener_count: 3,
      host: { display_name: 'Local DJ' },
    };
    community.publisherState = 'recovering';
    render(() => <InShell><Live /></InShell>);

    expect(screen.getByText('Recovering audio')).toBeVisible();
    expect(screen.getByText('3 listeners')).toBeVisible();
    await fireEvent.click(screen.getByRole('button', { name: 'End session' }));
    expect(community.end).toHaveBeenCalledOnce();
  });

  it('shows the real connection phase after playback starts', () => {
    community.host = {
      id: 'session-test',
      title: 'Saturday',
      listener_count: 0,
      host: { display_name: 'Local DJ' },
    };
    community.publisherState = 'connecting';

    render(() => <InShell><Live /></InShell>);

    expect(screen.getByText('Connecting audio')).toBeVisible();
    expect(screen.queryByText('About to start')).not.toBeInTheDocument();
  });

  it('hands out a public hub link that needs no station of its own', async () => {
    community.host = {
      id: 'session-test',
      title: 'Saturday',
      listener_count: 0,
      host: { display_name: 'Local DJ' },
    };
    const writeText = vi.fn().mockResolvedValue(undefined);
    vi.stubGlobal('navigator', { clipboard: { writeText } });

    render(() => <InShell><Live /></InShell>);
    await fireEvent.click(screen.getByRole('button', { name: 'Share room' }));

    expect(writeText).toHaveBeenCalledWith('https://hub.test/live/?session=session-test');
    expect(await screen.findByRole('button', { name: 'Link copied' })).toBeVisible();
    vi.unstubAllGlobals();
  });

  it('tells the DJ how long the air has been silent', () => {
    community.host = {
      id: 'session-test',
      title: 'Saturday',
      listener_count: 2,
      host: { display_name: 'Local DJ' },
    };
    community.publisherState = 'connected';
    const since = Date.now();
    community.program = {
      transport: 'paused',
      paused_since: since,
      emitted_at: since + 95_000,
      primary: { title: 'Hyperballad', artist: 'Björk' },
    };

    render(() => <InShell><Live /></InShell>);

    expect(screen.getByText('You have been silent on air for 1:35.')).toBeVisible();
    expect(screen.queryByText('Your Soundsible master is live.')).not.toBeInTheDocument();
  });

  it('keeps a short gap between songs out of the host card', () => {
    community.host = {
      id: 'session-test',
      title: 'Saturday',
      listener_count: 2,
      host: { display_name: 'Local DJ' },
    };
    community.publisherState = 'connected';
    const since = Date.now();
    community.program = {
      transport: 'paused',
      paused_since: since,
      emitted_at: since + 4000,
      primary: { title: 'Hyperballad', artist: 'Björk' },
    };

    render(() => <InShell><Live /></InShell>);

    expect(screen.getByText('Your Soundsible master is live.')).toBeVisible();
  });

  it('refuses to let the DJ join their own room and cut their own broadcast', () => {
    community.host = {
      id: 'session-test',
      title: 'Saturday',
      listener_count: 1,
      host: { display_name: 'Local DJ' },
    };
    community.sessions = [{
      id: 'session-test',
      status: 'live',
      title: 'Saturday',
      listener_count: 1,
      host: { id: 'me', display_name: 'Local DJ' },
      created_at: 1,
      updated_at: 1,
      whep_url: 'https://relay.test/media/whep',
    }];

    render(() => <InShell><Live /></InShell>);

    expect(screen.getByText(/Your room/)).toBeVisible();
    expect(screen.getByRole('button', { name: /Your room/ })).toBeDisabled();
  });

  it('marks a resting room in the directory instead of pretending it is playing', () => {
    community.sessions = [{
      id: 'other-session',
      status: 'live',
      title: 'Late shift',
      listener_count: 8,
      host: { id: 'dj', display_name: 'Remote DJ' },
      created_at: 1,
      updated_at: 1,
      whep_url: 'https://relay.test/media/whep',
      program: {
        transport: 'paused',
        paused_since: 1,
        emitted_at: 2,
        primary: { title: 'Hyperballad', artist: 'Björk' },
      },
    }];

    render(() => <InShell><Live /></InShell>);

    expect(screen.getByText('On a break')).toHaveAttribute('data-status', 'paused');
  });

  it('blocks broadcasting from an insecure IP origin and offers localhost', () => {
    community.secure = false;

    render(() => <InShell><Live /></InShell>);

    expect(screen.getByRole('button', { name: 'Go live' })).toBeDisabled();
    expect(screen.getByText(/Live broadcasting needs HTTPS/)).toBeVisible();
    expect(screen.getByRole('link', { name: 'Go live on the secure station' }))
      .toHaveAttribute('href', 'https://station.tail.test/player/#/live?handoff=live');
  });

  it('publishes the session on the way out, so the secure origin finds it there', async () => {
    community.secure = false;

    render(() => <InShell><Live /></InShell>);
    await fireEvent.click(screen.getByRole('link', { name: 'Go live on the secure station' }));

    expect(stores.publishSession).toHaveBeenCalledOnce();
  });

  it('gives an insecure station without a secure address the command that makes one', () => {
    community.secure = false;
    community.config = { ...community.config, secure_url: undefined as unknown as string };

    render(() => <InShell><Live /></InShell>);

    expect(screen.getByRole('button', { name: 'Go live' })).toBeDisabled();
    expect(screen.getByText('tailscale serve --bg --yes 5005')).toBeVisible();
    expect(screen.queryByRole('link', { name: 'Go live on the secure station' })).not.toBeInTheDocument();
  });

  it('opens the room by itself when the secure station was opened to go live', async () => {
    window.history.replaceState(null, '', '/player/#/live?handoff=live');

    render(() => <InShell><Live /></InShell>);

    await vi.waitFor(() => expect(community.create).toHaveBeenCalledWith('Session by Local DJ'));
    // The marker is spent: reloading the page is an ordinary visit to Live.
    expect(window.location.hash).toBe('#/live');
  });

  it('waits for the relay rather than opening a room it cannot publish to', async () => {
    window.history.replaceState(null, '', '/player/#/live?handoff=live');
    community.error = 'loading';

    render(() => <InShell><Live /></InShell>);
    await Promise.resolve();

    expect(community.create).not.toHaveBeenCalled();
  });

  it('does not start a second room for a station that is already on air', async () => {
    window.history.replaceState(null, '', '/player/#/live?handoff=live');
    community.host = {
      id: 'session-test',
      title: 'Saturday',
      listener_count: 0,
      host: { display_name: 'Local DJ' },
    };

    render(() => <InShell><Live /></InShell>);
    await Promise.resolve();

    expect(community.create).not.toHaveBeenCalled();
  });

  it('leaves an ordinary visit to Live alone', async () => {
    render(() => <InShell><Live /></InShell>);
    await Promise.resolve();

    expect(community.create).not.toHaveBeenCalled();
  });
});

// Navigation behavior is covered by the router integration and browser tests.
describe('Renaming a live room', () => {
  beforeEach(() => {
    community.host = {
      id: 'session-test',
      title: 'Saturday',
      listener_count: 2,
      host: { display_name: 'Local DJ' },
    };
    community.publisherState = 'connected';
  });

  it('opens a labelled field from a visible command, starting from the current name', async () => {
    render(() => <InShell><Live /></InShell>);

    await fireEvent.click(screen.getByRole('button', { name: 'Rename' }));
    const field = screen.getByLabelText('Room name');

    expect(field).toHaveValue('Saturday');
    await vi.waitFor(() => expect(field).toHaveFocus());
  });

  it('saves only the name and closes the field', async () => {
    render(() => <InShell><Live /></InShell>);
    await fireEvent.click(screen.getByRole('button', { name: 'Rename' }));
    await fireEvent.input(screen.getByLabelText('Room name'), { target: { value: '  Sunday set ' } });
    await fireEvent.click(screen.getByRole('button', { name: 'Save' }));

    expect(community.rename).toHaveBeenCalledWith('Sunday set');
    await vi.waitFor(() => expect(screen.queryByLabelText('Room name')).toBeNull());
    expect(community.end).not.toHaveBeenCalled();
    expect(community.create).not.toHaveBeenCalled();
  });

  it('keeps the edit open with the typed name when the rename fails', async () => {
    community.rename.mockRejectedValue(new Error('offline'));
    render(() => <InShell><Live /></InShell>);
    await fireEvent.click(screen.getByRole('button', { name: 'Rename' }));
    await fireEvent.input(screen.getByLabelText('Room name'), { target: { value: 'Sunday set' } });
    await fireEvent.click(screen.getByRole('button', { name: 'Save' }));

    expect(await screen.findByRole('alert')).toHaveTextContent('Could not rename the room.');
    expect(screen.getByLabelText('Room name')).toHaveValue('Sunday set');
    expect(screen.getByLabelText('Room name')).toHaveAttribute('aria-invalid', 'true');
    expect(screen.getByLabelText('Room name')).toHaveFocus();
  });

  it('cancels with Escape without sending anything', async () => {
    render(() => <InShell><Live /></InShell>);
    await fireEvent.click(screen.getByRole('button', { name: 'Rename' }));
    await fireEvent.input(screen.getByLabelText('Room name'), { target: { value: 'Discarded' } });
    await fireEvent.keyDown(screen.getByLabelText('Room name'), { key: 'Escape' });

    expect(screen.queryByLabelText('Room name')).toBeNull();
    expect(screen.getByRole('heading', { name: 'Saturday' })).toBeInTheDocument();
    expect(community.rename).not.toHaveBeenCalled();
    await vi.waitFor(() => expect(screen.getByRole('button', { name: 'Rename' })).toHaveFocus());
  });
});

vi.mock('../../shell/NavigationMenu', () => ({ NavigationMenuButton: () => null }));
