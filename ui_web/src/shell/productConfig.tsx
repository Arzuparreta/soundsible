import { createContext, useContext, type Component, type JSX, type ParentProps } from 'solid-js';
import type { MenuAction } from '../design/ActionMenu';
import type { MenuEvent } from '../lib/menuEvent';
import type { DropSlot } from '../lib/dragReorder';
import type { NavigationConfig } from '../lib/navigation';
import type { SectionCatalog, SettingCapabilities } from '../lib/settingsCatalog';
import type { SettingsEntry, SettingsGroupSpec } from '../lib/settingsIndex';
import type { Track } from '../types/music';
import type { PlayerTrackListEntry, PlayerTrackListSection } from './PlayerTrackList';
import { t } from '../lib/i18n';

export interface ShellBrandConfig {
  name: () => string;
  wordmark?: () => string;
  iconSrc?: string;
}

export interface ShellSettingsSection extends SettingsEntry {
  tone: 'accent' | 'info' | 'success' | 'warning' | 'danger' | 'neutral';
  icon: () => JSX.Element;
  content: () => JSX.Element;
}

export interface ShellSettingsConfig {
  sections: () => ShellSettingsSection[];
  groups: () => SettingsGroupSpec[];
  catalog: Record<string, SectionCatalog>;
  capabilities: () => SettingCapabilities;
}

export interface ShellSecondaryModeConfig {
  id: string;
  tabLabel: () => string;
  badge?: string;
  stageLabel: () => string;
  available: () => boolean;
  active: () => boolean;
  onEnter: () => void;
  onExit: () => void;
  panel: Component<{
    panel: string;
    onPanelChange: (panel: string) => void;
    surfaceOpen: boolean;
    panelsReady?: boolean;
  }>;
  listPanelId: string;
  listLabel: () => string;
  listCount: () => number;
  compactLabel?: () => string;
}

export interface ShellAuxiliaryPanelConfig {
  available: () => boolean;
  label: () => string;
  activeLabel: () => string;
  compactLabel: () => string;
  loadingLabel: () => string;
  icon: () => JSX.Element;
  renderDesktop: () => JSX.Element;
  renderCompact: () => JSX.Element;
  overflowActions?: (track: Track, mode: string) => MenuAction[];
}

export interface ShellQueueEntryRowProps {
  entry: PlayerTrackListEntry;
  shared?: boolean;
  disabled: boolean;
  editing: boolean;
  onEditingChange: (editing: boolean) => void;
  onMove: (direction: -1 | 1) => void;
  onOpenMenu: (event?: MenuEvent) => void;
}

export interface ShellPlayerSurfaceExtensions {
  secondaryMode?: ShellSecondaryModeConfig;
  auxiliaryPanel?: ShellAuxiliaryPanelConfig;
  renderStageMeta?: (track: Track, opts: { onCloseSurface?: () => void }) => JSX.Element;
  renderStageInfoActions?: (track: Track, opts: { compact: boolean }) => JSX.Element;
  openStageTrackMenu?: (track: Track) => void;
  buildTrackMenu?: (track: Track, opts: { auto: boolean }) => MenuAction[];
  buildQueueSections?: () => PlayerTrackListSection[];
  onReorderQueue?: (id: string, slot: DropSlot) => void;
  queueHeaderActions?: () => JSX.Element;
  queueAlternateView?: {
    available: () => boolean;
    label: () => string;
    render: () => JSX.Element;
  };
  renderQueueEntryRow?: (props: ShellQueueEntryRowProps) => JSX.Element;
  /** The line under a queue row title, inside the row's subtitle typography. Default: the artist. */
  renderQueueEntrySubtitle?: (entry: PlayerTrackListEntry) => JSX.Element;
  onFirstOpen?: () => void;
}

export interface ShellProductConfig {
  brand: ShellBrandConfig;
  navigation: NavigationConfig & {
    supportsDestination?: (href: string) => boolean;
    badgeFor?: (href: string) => number | undefined;
    sidebarFooter?: () => JSX.Element;
    drawerFooter?: () => JSX.Element;
  };
  settings?: ShellSettingsConfig;
  banners?: Component[];
  backgroundServices?: Component[];
  overlays?: Component[];
  componentsNotice?: {
    crossLinkKey: 'classic' | 'main';
    crossLinkLabel: () => string;
  };
  player: ShellPlayerSurfaceExtensions & {
    modeLabel: () => string;
    emptyBar?: {
      title: () => string;
      hint: () => string;
      actionLabel: () => string;
      hidden?: () => boolean;
      onOpen?: () => void;
    };
    renderCoverBadge?: () => JSX.Element;
    renderMiniTitle?: (track: Track) => JSX.Element;
    renderMiniSubtitle?: (track: Track, opts: { mobile: boolean }) => JSX.Element;
    renderSkipIcon?: (opts: { backward?: boolean; size?: number }) => JSX.Element | undefined;
    loadSurfaceExtensions?: () => Promise<ShellPlayerSurfaceExtensions>;
  };
}

const defaultProductConfig: ShellProductConfig = {
  brand: {
    name: () => t('brand.soundsible'),
    iconSrc: `${import.meta.env.BASE_URL}icons/icon-192.png`,
  },
  navigation: {
    items: [],
    groups: [],
    defaultBottom: ['/'],
  },
  settings: {
    sections: () => [],
    groups: () => [],
    catalog: {},
    capabilities: () => ({ admin: false, sharedLinks: false, station: true }),
  },
  player: {
    modeLabel: () => t('nowPlaying.modeLabel'),
  },
};

const ProductConfigContext = createContext<ShellProductConfig>();

export function ShellProvider(props: ParentProps<{ config: ShellProductConfig }>) {
  const reactiveConfig: ShellProductConfig = {
    get brand() { return props.config.brand; },
    get navigation() { return props.config.navigation; },
    get settings() { return props.config.settings; },
    get banners() { return props.config.banners; },
    get backgroundServices() { return props.config.backgroundServices; },
    get overlays() { return props.config.overlays; },
    get componentsNotice() { return props.config.componentsNotice; },
    get player() { return props.config.player; },
  };
  return (
    <ProductConfigContext.Provider value={reactiveConfig}>
      {props.children}
    </ProductConfigContext.Provider>
  );
}

export function hasShellProvider(): boolean {
  return useContext(ProductConfigContext) !== undefined;
}

export function useProductConfig(): ShellProductConfig {
  return useContext(ProductConfigContext) ?? defaultProductConfig;
}
