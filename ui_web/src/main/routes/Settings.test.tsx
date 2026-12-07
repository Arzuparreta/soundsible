import { createSignal } from 'solid-js';
import { fireEvent, render, screen, waitFor } from '@solidjs/testing-library';
import { HashRouter, Route, type RouteSectionProps } from '@solidjs/router';
import { beforeEach, afterEach, describe, expect, it, vi } from 'vitest';
import { AppBar, PageIndicator } from '../../shell/AppBar';
import { TabBar } from '../../shell/TabBar';
import { NavRow } from '../../shell/SettingsRows';
import { OverlayOutlet, openOverlay } from '../../lib/overlay';
import { setLocale } from '../../lib/i18n';
import { setMediaQuery } from '../../test-setup';
import { SETTINGS_CATALOG } from '../../lib/settingsCatalog';
import { ShellProvider } from '../../shell/productConfig';
import { soundsibleProductConfig } from '../components/soundsibleProduct';
import Settings from './Settings';

const [admin, setAdmin] = createSignal(true);
vi.mock('../components/SettingsSections', () => {
  const sections = [
    { id: 'account', title: () => 'Cuenta', blurb: () => 'Tu perfil', icon: () => null,
      keywords: () => ['contraseña'], content: () => 'Perfil' },
    { id: 'devices', title: () => 'Dispositivos', blurb: () => 'Conexiones', icon: () => null,
      keywords: () => [], content: () => <>
        <button onClick={() => openOverlay(() => <button>Confirmar</button>, { ariaLabel: 'Emparejar' })}>Emparejar</button>
        <NavRow href="/downloads" label="Descargas" />
      </> },
    { id: 'users', title: () => 'Usuarios', blurb: () => 'Administración', icon: () => null,
      keywords: () => [], content: () => 'Administrar usuarios' },
  ];
  const visibleSections = () => sections.filter((section) => section.id !== 'users' || admin());
  const groups = [{ label: () => 'Preferencias', ids: sections.map((section) => section.id) }];
  const capabilities = () => ({ admin: admin(), sharedLinks: false, station: true });
  return {
    SETTINGS_GROUPS: groups,
    visibleSections,
    findSection: (id?: string) => visibleSections().find((section) => section.id === id),
    settingsCapabilities: capabilities,
    soundsibleSettingsConfig: {
      sections: visibleSections,
      groups: () => groups,
      catalog: SETTINGS_CATALOG,
      capabilities,
    },
  };
});

function mount(path = '/settings') {
  window.history.replaceState({}, '', `/player/#${path}`);
  const Root = (props: RouteSectionProps) => (
    <ShellProvider config={soundsibleProductConfig}>
      <main><AppBar /><PageIndicator /><div data-app-outlet>{props.children}</div></main><TabBar /><OverlayOutlet />
    </ShellProvider>
  );
  return render(() => <HashRouter root={Root}>
    <Route path="/settings" component={Settings} />
    <Route path="/settings/:section" component={Settings} />
    <Route path="/downloads" component={() => <h1>Descargas</h1>} />
    <Route path="/search" component={() => <h1>Buscar música</h1>} />
  </HashRouter>);
}

/** The route and its query, read apart: HashRouter keeps both in the hash. */
function where() {
  const [path, query = ''] = window.location.hash.split('?');
  return { path, params: new URLSearchParams(query) };
}

beforeEach(async () => {
  await setLocale('es');
  setAdmin(true);
  setMediaQuery('(min-width: 1024px)', false);
});
afterEach(() => setMediaQuery('(min-width: 1024px)', false));

describe('integrated settings routes', () => {
  it('keeps navigation available through categories, back and forward', async () => {
    mount('/search');
    fireEvent.click(screen.getByRole('link', { name: 'Ajustes' }));
    await screen.findByRole('heading', { name: 'Ajustes' });
    fireEvent.click(screen.getByRole('button', { name: /Dispositivos/ }));
    await screen.findByRole('heading', { name: 'Dispositivos' });
    expect(window.location.hash).toBe('#/settings/devices');
    expect(screen.getByRole('link', { name: 'Ajustes' })).toHaveAttribute('aria-current', 'page');
    expect(screen.queryByRole('dialog')).toBeNull();
    window.history.back();
    await screen.findByRole('heading', { name: 'Ajustes' });
    window.history.back();
    await screen.findByRole('heading', { name: 'Buscar música' });
    window.history.forward();
    await screen.findByRole('heading', { name: 'Ajustes' });
    window.history.forward();
    await screen.findByRole('heading', { name: 'Dispositivos' });
    fireEvent.click(screen.getByRole('link', { name: 'Descubrir' }));
    await screen.findByRole('heading', { name: 'Buscar música' });
  });

  it('keeps direct links on their URL and the mobile back button inside settings', async () => {
    mount('/settings/devices');
    await screen.findByRole('heading', { name: 'Dispositivos' });
    expect(window.location.hash).toBe('#/settings/devices');
    fireEvent.click(screen.getByRole('button', { name: 'Volver' }));
    await screen.findByRole('heading', { name: 'Ajustes' });
    expect(window.location.hash).toBe('#/settings');
  });

  it.each(['/settings/removed', '/settings/users'])('replaces invalid or inaccessible route %s', async (path) => {
    setAdmin(false);
    mount(path);
    await waitFor(() => expect(window.location.hash).toBe('#/settings'));
    expect(screen.queryByText('Administrar usuarios')).toBeNull();
    expect(screen.getByRole('heading', { name: 'Ajustes' })).toBeInTheDocument();
  });

  it('returns to the index when permission is revoked while a section is open', async () => {
    mount('/settings/users');
    await screen.findByText('Administrar usuarios');
    setAdmin(false);
    await waitFor(() => expect(window.location.hash).toBe('#/settings'));
    expect(screen.queryByText('Administrar usuarios')).toBeNull();
  });

  it('shows the desktop default without rewriting history when the layout changes', async () => {
    setMediaQuery('(min-width: 1024px)', true);
    const view = mount();
    await screen.findByRole('heading', { name: 'Cuenta' });
    expect(window.location.hash).toBe('#/settings');
    expect(view.container.querySelectorAll('[data-primary-scroll]')).toHaveLength(1);
    setMediaQuery('(min-width: 1024px)', false);
    expect(screen.queryByRole('heading', { name: 'Cuenta' })).toBeNull();
    expect(window.location.hash).toBe('#/settings');
    expect(view.container.querySelectorAll('[data-primary-scroll]')).toHaveLength(1);
  });

  it('dismisses an action dialog with Escape without leaving settings', async () => {
    mount('/settings/devices');
    fireEvent.click(await screen.findByRole('button', { name: 'Emparejar' }));
    expect(screen.getByRole('dialog', { name: 'Emparejar' })).toBeInTheDocument();
    fireEvent.keyDown(window, { key: 'Escape' });
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(screen.getByRole('heading', { name: 'Dispositivos' })).toBeInTheDocument();
    fireEvent.keyDown(window, { key: 'Escape' });
    expect(window.location.hash).toBe('#/settings/devices');
  });

  it('keeps the search in the URL, so coming back from a result finds the results', async () => {
    mount('/settings');
    const field = await screen.findByPlaceholderText('Buscar en ajustes');
    const depth = window.history.length;

    fireEvent.input(field, { target: { value: 'contra' } });
    fireEvent.input(field, { target: { value: 'contraseña' } });
    await waitFor(() => expect(where().params.get('q')).toBe('contraseña'));
    // Typing refines the entry you are on; it does not stack one per key.
    expect(window.history.length).toBe(depth);

    fireEvent.click(screen.getByRole('button', { name: /Cambiar contraseña/ }));
    await screen.findByRole('heading', { name: 'Cuenta' });
    expect(where().path).toBe('#/settings/account');
    expect(where().params.get('setting')).toBe('change-password');

    window.history.back();
    await screen.findByRole('heading', { name: 'Ajustes' });
    expect(screen.getByPlaceholderText('Buscar en ajustes')).toHaveValue('contraseña');
    fireEvent.click(screen.getByRole('button', { name: /Cambiar contraseña/ }));
    await screen.findByRole('heading', { name: 'Cuenta' });

    fireEvent.click(screen.getByRole('button', { name: 'Volver' }));
    await screen.findByRole('heading', { name: 'Ajustes' });
    expect(where()).toEqual({ path: '#/settings', params: new URLSearchParams({ q: 'contraseña' }) });
    expect(screen.getByRole('button', { name: /Cambiar contraseña/ })).toBeInTheDocument();
  });

  it('drops the landing but not the search when a dead section is replaced', async () => {
    mount('/settings/removed?q=perfil&setting=change-name');
    await waitFor(() => expect(where().path).toBe('#/settings'));
    expect(where().params.toString()).toBe('q=perfil');
    expect(screen.getByRole('button', { name: /Cambiar nombre/ })).toBeInTheDocument();
  });

  it('opens a category from the index without carrying anything along', async () => {
    mount('/settings');
    fireEvent.click(await screen.findByRole('button', { name: /Dispositivos/ }));
    await screen.findByRole('heading', { name: 'Dispositivos' });
    expect(window.location.hash).toBe('#/settings/devices');
  });

  it('routes settings rows to other pages and restores the category on back', async () => {
    mount('/settings/devices');
    fireEvent.click(await screen.findByRole('link', { name: 'Descargas' }));
    await screen.findByRole('heading', { name: 'Descargas' });
    window.history.back();
    await screen.findByRole('heading', { name: 'Dispositivos' });
  });
});
