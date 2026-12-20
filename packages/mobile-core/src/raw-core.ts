// The seam between the app and the Rust core.
//
// `RawCore` mirrors the UniFFI exports of crates/type-ffi one-to-one:
// structured inputs/outputs are JSON strings (the same serde shapes the
// desktop Tauri commands speak), and function names are the camelCase form
// uniffi-bindgen-react-native generates from the Rust snake_case exports.
//
// The app never imports the generated turbo module directly. Instead the
// entry point calls `setRawCore(...)` once with either the generated module
// (wired on a Mac — see the package README) or the in-memory mock
// (`mock-core.ts`) when the native library isn't built, e.g. in Expo Go or
// on CI. Everything else goes through `getRawCore()`.

/** Host-implemented transcription backend (FFI foreign trait). */
export interface RawTranscriptionProvider {
  /** Stable identifier used in error messages, e.g. "apple-speech". */
  id(): string;
  /** Transcribe the audio file at `audioPath` (absolute) into plain text. */
  transcribe(audioPath: string): string | Promise<string>;
}

export interface RawCore {
  /** Must be called before anything else. Idempotent across JS reloads. */
  initCore(appDataDir: string, documentsDir: string | undefined): void | Promise<void>;

  // ── Notes ──
  getTree(): Promise<string>;
  readNote(path: string): Promise<string>;
  readNoteIfExists(path: string): Promise<string | null | undefined>;
  readNoteForEditing?(path: string): Promise<string | null | undefined>;
  listNoteSummaries(paths: string[]): Promise<string>;
  createNote(argsJson: string): Promise<string>;
  writeNote(path: string, content: string): Promise<void>;
  writeNoteChecked?(path: string, content: string, baseline: string): Promise<void>;
  deleteNoteChecked?(path: string, baseline: string): Promise<void>;
  setNoteTimestamp(argsJson: string): Promise<void>;
  updateNoteMarkers(argsJson: string): Promise<void>;
  updateNoteTags(argsJson: string): Promise<void>;
  readTagRegistry(): Promise<string>;
  writeTagRegistry(registryJson: string): Promise<void>;
  getNoteMeta(path: string): Promise<string>;
  listNotePreviews(paths: string[]): Promise<string>;
  moveItems(items: string[], destination: string): Promise<void>;
  deleteItems(items: string[]): Promise<void>;
  renameItem(path: string, newName: string): Promise<string>;
  setOrder(argsJson: string): Promise<void>;

  // ── Working folders ("profiles") + device app config ──
  getProfiles(): Promise<string>;
  createProfile(argsJson: string): Promise<string>;
  setActiveProfile(profileId: string): Promise<string>;
  setProfileNotesRoot(profileId: string, notesRoot: string): Promise<string>;
  updateProfile(argsJson: string): Promise<string>;
  deleteProfile(profileId: string): Promise<string>;
  updateProfileSettings(argsJson: string): Promise<string>;
  updateAppConfig(argsJson: string): Promise<string>;
  createProfilesBackupZip(): Promise<string>;
  exportProfilesToDocuments(): Promise<string>;

  // ── Git sync ──
  generateSshKey(): Promise<string>;
  getSshPublicKey(): Promise<string | undefined>;
  deleteSshKey(): Promise<void>;
  getGitStatus(): Promise<string>;
  getGitHistory(argsJson: string | undefined): Promise<string>;
  connectGitRepo(argsJson: string): Promise<string>;
  mailboxSync?(argsJson: string): Promise<string>;
  gitSyncCycle?(argsJson: string): Promise<string>;
  gitPull(argsJson: string): Promise<string>;
  gitCommit(argsJson: string): Promise<string>;
  gitPush(argsJson: string): Promise<string>;
  startIrohSyncClient(argsJson: string): Promise<string>;
  /** JSON `IrohClientStatus | null` for the Sync screen's connection panel.
   * Optional: absent in native modules generated before it existed. */
  irohClientStatus?(remoteUrl: string): Promise<string>;
  sendCapture?(id: string, createdMs: bigint, body: string, audioPath: string | undefined): Promise<void>;
  archiveMobileAudioWithIroh(): Promise<string>;
  setMobileAudioGitExclusion(enabled: boolean): Promise<void>;
  /** Snapshot of the in-flight pull/push transfer progress (sync read).
   * Optional: absent in native modules generated before it existed —
   * `core-api` feature-detects and reports idle instead. */
  getGitSyncProgress?(): string;

  // ── Recordings ──
  saveAudioRecording(argsJson: string): Promise<string>;
  saveAudioRecordingFromFile?(sourcePath: string, argsJson: string): Promise<string>;
  getRecordingPlaybackPath?(path: string): Promise<string>;
  queueRecordingTranscriptions(argsJson: string): Promise<string>;
  queueProviderTranscriptions(provider: RawTranscriptionProvider): Promise<string>;
  listRecordings(): Promise<string>;
  readRecordingAudio(path: string): Promise<string>;
  pruneMobileAudioCache(): Promise<string>;

  // ── Photo attachments ──
  saveHandwritingAttachment(argsJson: string): Promise<string>;
  saveHandwritingAttachmentFromFile?(sourcePath: string, argsJson: string): Promise<string>;
  sealDraft?(content: string): Promise<string>;
  openDraft?(content: string): Promise<string>;

  // ── Security ──
  getSecurityState(): Promise<string>;
  enableSecurity(argsJson: string): Promise<string>;
  lockSecurity(): Promise<string>;
  unlockSecurity(argsJson: string): Promise<string>;
  setSecurityPreferences(argsJson: string): Promise<string>;
}

let rawCore: RawCore | null = null;
type CoreCallRunner = <T>(method: string, run: () => Promise<T>) => Promise<T>;
let runner: CoreCallRunner | null = null;
let observedCore: RawCore | null = null;
export const setCoreCallRunner = (next: CoreCallRunner | null) => { runner = next; observedCore = null; };

export const setRawCore = (core: RawCore) => {
  rawCore = core;
  observedCore = null;
};

export const isRawCoreSet = () => rawCore !== null;

export const getRawCore = (): RawCore => {
  if (!rawCore) {
    throw new Error(
      "Rust core is not wired. Call setRawCore(...) at app startup — with the " +
        "generated native module (see packages/mobile-core/README.md) or with " +
        "createMockCore() for demo mode."
    );
  }
  if (!runner) return rawCore;
  const target = rawCore;
  observedCore ??= new Proxy(target, {
    get(core, key) {
      const value = Reflect.get(core, key);
      if (typeof value !== "function") return value;
      return (...args: unknown[]) => runner ? runner(String(key), () => value.apply(core, args)) : value.apply(core, args);
    },
  });
  return observedCore;
};
