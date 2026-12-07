export type ClassicTitleLanguageMode = 'app' | 'original';

export interface ClassicComposer {
  id: string;
  mbid?: string | null;
  openopus_id?: string | null;
  name: string;
  short_name: string;
  birth_year?: number | null;
  death_year?: number | null;
  epoch: string;
  country?: string | null;
  portrait_url?: string | null;
  description?: string | null;
  popular?: boolean;
  recommended?: boolean;
  aliases?: string[];
  works?: ClassicWork[];
}

export interface ClassicMovement {
  position: number;
  mbid?: string | null;
  title: string;
  titles?: Record<string, string>;
  attacca_next?: boolean;
  duration?: number;
  video_id?: string | null;
  track_id?: string | null;
  verified?: boolean;
  source_kind?: string;
  source?: string;
  confidence?: number;
  confidence_reason?: string;
  deezer_id?: string;
  isrc?: string | null;
}

export interface ClassicWork {
  id: string;
  mbid?: string | null;
  composer_id: string;
  composer?: ClassicComposer | null;
  title: string;
  display_title: string;
  title_original?: string | null;
  title_source?: string;
  titles?: Record<string, string>;
  catalogue_number?: string | null;
  key?: string | null;
  genre?: string | null;
  year?: number | null;
  nickname?: string | null;
  instrumentation?: string | null;
  popular?: boolean;
  recommended?: boolean;
  movements: ClassicMovement[];
}

export interface ClassicPerformerCredit {
  id: string;
  name: string;
  role: 'conductor' | 'soloist' | 'orchestra' | 'ensemble' | 'choir' | 'performer' | string;
  instrument?: string | null;
}

export interface ClassicReleaseTrack {
  deezer_id: string;
  title: string;
  duration: number;
  isrc?: string | null;
  track_position?: number | null;
  disk_number?: number;
  movement_position?: number;
  score?: number;
}

export interface ClassicRelease {
  id: string;
  source?: string;
  title: string;
  label?: string | null;
  release_date?: string | null;
  year?: number | null;
  cover?: string | null;
  nb_tracks?: number;
  completeness: 'complete' | 'partial' | 'excerpt' | 'local' | string;
  is_excerpt?: boolean;
  is_compilation?: boolean;
  matched_count?: number;
  total_movements?: number;
  tracks?: ClassicReleaseTrack[];
  missing_movements?: { position: number; title: string }[];
}

export interface ClassicAudioStatus {
  status: 'unknown' | 'resolved' | 'playable' | 'partial' | 'unresolved' | 'unavailable' | string;
  source_kind?: string | null;
  matched_release_id?: string | null;
  resolved_at?: number;
}

export interface ClassicRecording {
  id: string;
  work_id: string;
  source?: string;
  performers: ClassicPerformerCredit[];
  performers_summary: string;
  year?: number | null;
  label?: string | null;
  cover?: string | null;
  completeness: string;
  is_excerpt?: boolean;
  is_compilation?: boolean;
  matched_count?: number;
  total_movements?: number;
  missing_movements?: { position: number; title: string }[];
  primary_release?: ClassicRelease;
  releases?: ClassicRelease[];
  reissue_count?: number;
  merge_reasons?: string[];
  audio_status?: ClassicAudioStatus;
  movements?: ClassicMovement[];
}

export interface ClassicQ2Choice {
  id:
    | 'alternate_release'
    | 'missing_movements_only'
    | 'other_interpretations'
    | 'whole_work_video'
    | 'movement_by_movement'
    | 'unavailable'
    | string;
  number: number;
  available: boolean;
  warning?: string;
  releases?: {
    id: string;
    title?: string | null;
    label?: string | null;
    year?: number | null;
    completeness?: string | null;
    already_tried?: boolean;
  }[];
  missing_movements?: { position: number; title: string }[];
  matched_count?: number;
  interpretations?: {
    recording_id: string;
    performers_summary?: string | null;
    year?: number | null;
    label?: string | null;
    completeness?: string | null;
    status: string;
  }[];
  retry_after_sec?: number;
}

export interface ClassicWholeWorkCandidate {
  video_id: string;
  title?: string | null;
  channel?: string | null;
  duration?: number;
  expected_duration?: number;
  duration_delta?: number | null;
  thumbnail?: string | null;
}

export interface ClassicResolution {
  recording_id: string;
  work_id: string;
  status: 'resolved' | 'playable' | 'partial' | 'unresolved' | 'needs_selection' | 'unavailable' | string;
  source_kind?: string;
  source_warning?: string;
  mixed_performance_warning?: boolean;
  matched_release?: ClassicRelease | { id: string; title?: string | null; label?: string | null; year?: number | null } | null;
  movements: ClassicMovement[];
  choices?: ClassicQ2Choice[];
  candidates?: ClassicWholeWorkCandidate[];
  reason?: string;
  trace_id?: string | null;
  cached?: boolean;
  retry_after_sec?: number;
}

export interface ClassicTrace {
  trace_id: string;
  kind: string;
  work_id?: string | null;
  recording_id?: string | null;
  outcome: string;
  reason?: string;
  sources_tried?: string[];
  candidates?: unknown[];
  choices_offered?: unknown[];
  choice_taken?: Record<string, unknown> | null;
  timestamp: number;
  extra?: Record<string, unknown>;
}

export interface ClassicPlaylistItem {
  item_id: string;
  work_id: string;
  recording_id?: string | null;
  position: number;
  title?: string;
  work?: ClassicWork;
  recording?: ClassicRecording;
}

export interface ClassicPlaylist {
  id: string;
  name: string;
  description?: string;
  created_at?: number;
  updated_at?: number;
  items: ClassicPlaylistItem[];
}

export interface ClassicHistoryEntry {
  work_id: string;
  recording_id?: string | null;
  title?: string | null;
  composer_name?: string | null;
  performers_summary?: string | null;
  cover?: string | null;
  played_at: number;
}

export interface ClassicLibrarySnapshot {
  works: ClassicWork[];
  recordings: ClassicRecording[];
  composers: ClassicComposer[];
  performers: ClassicPerformerCredit[];
  playlists: ClassicPlaylist[];
  history: ClassicHistoryEntry[];
}

export interface ClassicPreferences {
  title_language_mode: ClassicTitleLanguageMode;
  developer_traces: boolean;
}

export interface ClassicImportWorkPreview {
  work_id: string;
  title: string;
  composer?: ClassicComposer | null;
  recording: ClassicRecording;
  match_reasons: string[];
  work: ClassicWork;
}

export interface ClassicImportPreview {
  works: ClassicImportWorkPreview[];
  playlists: {
    name: string;
    items: { work_id: string; recording_id?: string; title?: string; recording?: ClassicRecording }[];
  }[];
  tracks_scanned: number;
  matched_tracks: number;
}

export interface ClassicPerformerDetail extends ClassicPerformerCredit {
  appearances: {
    work_id: string;
    recording: ClassicRecording;
    work?: ClassicWork;
  }[];
}

export interface ComponentEntry {
  id: string;
  name: string;
  description: string;
  version: string | null;
  installed: boolean;
  enabled: boolean;
  required: boolean;
  web_path: string | null;
  api_prefix: string | null;
  has_data: boolean;
  used_by_account: boolean;
  can_manage: boolean;
  release_asset_name: string;
}

export interface ComponentsPayload {
  version: string;
  components: ComponentEntry[];
  links: {
    classic: string | null;
    main: string | null;
  };
  mobile_apps?: {
    classic_available: boolean;
    main_available: boolean;
    releases_url: string;
  };
}
