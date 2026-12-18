import { acceptCompletion, closeBrackets, closeBracketsKeymap, startCompletion } from '@codemirror/autocomplete';
import {
  cursorCharLeft,
  cursorCharRight,
  cursorLineBoundaryBackward,
  cursorLineBoundaryForward,
  cursorLineDown,
  cursorLineUp,
  defaultKeymap,
  history,
  historyKeymap,
  indentLess,
  indentMore,
  isolateHistory,
  redo,
  redoDepth,
  selectAll,
  toggleComment,
  undo,
  undoDepth,
} from '@codemirror/commands';
import { bracketMatching, foldGutter, foldKeymap, indentOnInput } from '@codemirror/language';
import {
  findNext,
  findPrevious,
  getSearchQuery,
  highlightSelectionMatches,
  replaceAll,
  replaceNext,
  SearchQuery,
  selectNextOccurrence,
  selectSelectionMatches,
  setSearchQuery,
} from '@codemirror/search';
import { setDiagnostics } from '@codemirror/lint';
import {
  type ChangeSet,
  Compartment,
  EditorSelection,
  EditorState,
  type Extension,
  Facet,
  Prec,
  type StateEffect,
  Transaction,
} from '@codemirror/state';
import {
  drawSelection,
  dropCursor,
  EditorView,
  highlightActiveLineGutter,
  highlightSpecialChars,
  type KeyBinding,
  keymap,
  lineNumbers,
  rectangularSelection,
  type ViewUpdate,
} from '@codemirror/view';

import type {
  AppShortcut,
  ChangeSetJson,
  ConfigurePayload,
  ContributedLanguage,
  ContributionsPayload,
  DiagnosticItem,
  DiffMode,
  DiffOpenPayload,
  DiffResult,
  DocOpenPayload,
  DocumentEdits,
  EditorCommand,
  EditorMessageType,
  EditorToHost,
  ErrorCode,
  HostMessageType,
  HostToEditor,
  LanguageId,
  Palette,
  SearchPayload,
  Selection,
  SnapshotResult,
} from '../protocol/types';
import { APP_SHORTCUTS } from '../protocol/types';
import type { DecorationRange } from '../protocol/types';
import { cursorLineHighlight } from './active_line';
import { extensionDecorations, setOwnerDecorations } from './extension_decorations';
import { browserScheduler, ChangeBatcher, type Scheduler } from './batcher';
import { languageExtensionOf } from './contributions';
import { chunkCount, diffTheme, inlineDiff, revertChunk, SplitDiff } from './diff';
import { insertIndent } from './indent';
import { languageExtension } from './languages';
import { type LanguageHost, LanguageLayer, toLintDiagnostic } from './lsp';
import type { PageRequester } from './requests';
import {
  countMatches,
  isSearchOpen,
  quietSearch,
  searchSession,
  sessionChanged,
  setSearchOpen,
  withValidQuery,
} from './search_session';
import { DEFAULT_PALETTE, fontSizeTheme, forgeTheme } from './theme';
import { browserTimingClock, CompletionTimings, type TimingClock } from './timings';

/** A rejected host command; the bridge turns it into an error response. */
export class EditorError extends Error {
  constructor(
    readonly code: ErrorCode,
    message: string,
  ) {
    super(message);
  }
}

export type Emit = <K extends EditorMessageType>(type: K, payload: EditorToHost[K]) => void;

export interface ControllerOptions {
  parent: HTMLElement;
  emit: Emit;
  scheduler?: Scheduler;
  /** Change-set batching window (EDITOR_ARCHITECTURE §2: ~150 ms). */
  batchDelayMs?: number;
  /** Cursor/scroll reports are throttled to one per window. */
  viewStateDelayMs?: number;
  /** Search counts are recomputed at most once per window. */
  searchStateDelayMs?: number;
  /** The page's own requests to the host (Phase 6 W5: language features). */
  requests?: PageRequester | null;
  /** The clock completion lists are timed with (Phase 6 W6: timings.ts). */
  timingClock?: TimingClock;
}

/** How many sent batches a document remembers, to map diagnostics from (W5). */
const RECENT_BATCHES = 32;

interface Config {
  palette: Palette;
  fontSize: number;
  lineWrapping: boolean;
  tabSize: number;
}

interface DocEntry {
  readonly id: string;
  state: EditorState;
  version: number;
  language: LanguageId;
  /** A contributed language's key (Phase 8 W3), or null for [language]. */
  contributed: string | null;
  readOnly: boolean;
  configGen: number;
  /** Scroll position captured when the document was last swapped out. */
  scroll: StateEffect<unknown> | null;
  /** Scroll position requested by doc.open, applied on first activation. */
  pendingScrollTop: number | null;
  history: { canUndo: boolean; canRedo: boolean } | null;
  /** The newest batches sent, by the version each made (`diag.set` maps from them). */
  recent: Array<{ version: number; changes: ChangeSet }>;
  /** The diff this document shows (Phase 7 W5), or null for none. */
  diff: { original: string; mode: DiffMode } | null;
}

/** Tags each document's state with its id, so updates can be attributed. */
const docIdFacet = Facet.define<string, string>({ combine: (values) => values[0] ?? '' });

/** Opening and closing the search session, and the language features, need the controller. */
type ViewCommand = Exclude<EditorCommand, 'openSearch' | 'closeSearch' | 'goToDefinition' | 'renameSymbol' | 'showHover'>;

const COMMANDS: Record<ViewCommand, (view: EditorView) => boolean> = {
  undo,
  redo,
  indentMore,
  indentLess,
  insertIndent,
  selectAll,
  cursorCharLeft,
  cursorCharRight,
  cursorLineUp,
  cursorLineDown,
  cursorLineStart: cursorLineBoundaryBackward,
  cursorLineEnd: cursorLineBoundaryForward,
  toggleComment,
  selectNextOccurrence,
  findNext: withValidQuery(findNext),
  findPrevious: withValidQuery(findPrevious),
  replaceNext: withValidQuery(replaceNext),
  replaceAll: withValidQuery(replaceAll),
  startCompletion,
  acceptCompletion,
  revertChunk,
  focus: (view) => {
    view.focus();
    return true;
  },
  blur: (view) => {
    view.contentDOM.blur();
    return true;
  },
};

function clampSelection(selection: Selection | undefined, length: number): EditorSelection | undefined {
  if (selection === undefined) return undefined;
  return EditorSelection.single(Math.min(selection.anchor, length), Math.min(selection.head, length));
}

function searchQueryFor(p: SearchPayload): SearchQuery {
  return new SearchQuery({
    search: p.query,
    caseSensitive: p.caseSensitive ?? false,
    regexp: p.regexp ?? false,
    wholeWord: p.wholeWord ?? false,
    replace: p.replace ?? '',
  });
}

function editableExtension(readOnly: boolean): Extension {
  return [EditorState.readOnly.of(readOnly), EditorView.editable.of(!readOnly)];
}

/**
 * One EditorView, one EditorState per open document (EDITOR_ARCHITECTURE §2).
 * Switching documents swaps states into the view, which keeps each
 * document's undo history, selection and scroll position, and avoids one
 * WebView per tab.
 */
export class EditorController implements LanguageHost {
  readonly view: EditorView;
  readonly scheduler: Scheduler;
  readonly requests: PageRequester | null;
  /** Each completion list's time, from the request to the frame that drew it (Phase 6 W6). */
  readonly timings: CompletionTimings;

  private readonly docs = new Map<string, DocEntry>();
  private activeId: string | null = null;
  private config: Config = { palette: DEFAULT_PALETTE, fontSize: 14, lineWrapping: false, tabSize: 4 };
  private configGen = 0;
  private readonly batcher: ChangeBatcher;
  private readonly language: LanguageLayer;
  private readonly viewStateDelayMs: number;
  private viewStateTimer: unknown = null;
  private composing = false;
  /**
   * The open search session (null when closed). It belongs to the page, not
   * to one document: every document activated while it is open gets it.
   */
  private searchSpec: SearchPayload | null = null;
  private readonly searchStateDelayMs: number;
  private searchStateTimer: unknown = null;

  private readonly themeSlot = new Compartment();
  private readonly fontSlot = new Compartment();
  private readonly wrapSlot = new Compartment();
  private readonly tabSlot = new Compartment();
  private readonly languageSlot = new Compartment();
  private readonly featuresSlot = new Compartment();
  /** The keys the extensions were given (Phase 8 W3). */
  private readonly keysSlot = new Compartment();
  private contributedLanguages = new Map<string, ContributedLanguage>();
  private contributedKeys: KeyBinding[] = [];
  private readonly editableSlot = new Compartment();
  /** The unified diff of the document in it (Phase 7 W5), empty for none. */
  private readonly diffSlot = new Compartment();

  /** Where a two-column diff is mounted, beside the hidden main view. */
  private readonly splitParent: HTMLElement;
  private split: { docId: string; view: SplitDiff } | null = null;

  constructor(private readonly options: ControllerOptions) {
    this.scheduler = options.scheduler ?? browserScheduler;
    this.requests = options.requests ?? null;
    this.timings = new CompletionTimings(options.timingClock ?? browserTimingClock);
    this.language = new LanguageLayer(this);
    this.viewStateDelayMs = options.viewStateDelayMs ?? 400;
    this.searchStateDelayMs = options.searchStateDelayMs ?? 100;
    this.batcher = new ChangeBatcher(
      (docId, changes) => this.emitChanges(docId, changes),
      options.batchDelayMs ?? 150,
      this.scheduler,
    );
    this.view = new EditorView({ parent: options.parent, state: this.idleState() });
    this.view.scrollDOM.addEventListener('scroll', () => this.scheduleViewState(), { passive: true });
    this.splitParent = options.parent.appendChild(document.createElement('div'));
    this.splitParent.className = 'cf-split-diff';
    this.splitParent.style.height = '100%';
    this.splitParent.style.display = 'none';
  }

  get activeDocId(): string | null {
    return this.activeId;
  }

  hasDoc(docId: string): boolean {
    return this.docs.has(docId);
  }

  /** The diff [docId] shows (Phase 7 W5), or null when it shows none. */
  diffMode(docId: string): DiffMode | null {
    return this.docs.get(docId)?.diff?.mode ?? null;
  }

  // ------------------------------------------------ LanguageHost (Phase 6 W5)

  docIdOf(state: EditorState): string {
    return state.facet(docIdFacet);
  }

  /** Sends [docId]'s pending edits, so the host has the text a request is about. */
  syncedVersion(docId: string): number | null {
    const entry = this.docs.get(docId);
    if (!entry) return null;
    this.batcher.flush(docId);
    return entry.version;
  }

  /** Routes one validated host message; the return value becomes the response result. */
  handle(type: HostMessageType, payload: unknown): unknown {
    switch (type) {
      case 'editor.configure':
        return this.configure(payload as ConfigurePayload);
      case 'editor.contributions':
        return this.setContributions(payload as ContributionsPayload);
      case 'doc.open':
        return this.open(payload as DocOpenPayload);
      case 'doc.activate':
        return this.activate((payload as HostToEditor['doc.activate']).docId);
      case 'doc.close':
        return this.close((payload as HostToEditor['doc.close']).docId);
      case 'doc.replace': {
        const p = payload as HostToEditor['doc.replace'];
        return this.replace(p.docId, p.text, p.version, p.baseVersion);
      }
      case 'doc.setLanguage': {
        const p = payload as HostToEditor['doc.setLanguage'];
        return this.setLanguage(p.docId, p.language, p.contributedLanguage ?? null);
      }
      case 'doc.flush':
        return this.flush((payload as HostToEditor['doc.flush']).docId);
      case 'doc.snapshot':
        return this.snapshot((payload as HostToEditor['doc.snapshot']).docId);
      case 'cmd.insert': {
        const p = payload as HostToEditor['cmd.insert'];
        return { inserted: this.insert(p.text, p.cursorOffset) };
      }
      case 'cmd.exec':
        return { ran: this.exec((payload as HostToEditor['cmd.exec']).command) };
      case 'cmd.gotoLine': {
        const p = payload as HostToEditor['cmd.gotoLine'];
        return this.gotoLine(p.line, p.column);
      }
      case 'search.set':
        return this.setSearch(payload as SearchPayload);
      case 'diag.set': {
        const p = payload as HostToEditor['diag.set'];
        return this.setDiagnostics(p.docId, p.version, p.items);
      }
      case 'doc.decorations': {
        const p = payload as HostToEditor['doc.decorations'];
        return this.setExtensionDecorations(p.docId, p.owner, p.ranges);
      }
      case 'doc.applyEdits':
        return this.applyEdits((payload as HostToEditor['doc.applyEdits']).documents);
      case 'probe.read':
        return this.timings.read((payload as HostToEditor['probe.read']).clear ?? false);
      case 'diff.open':
        return this.openDiff(payload as DiffOpenPayload);
      case 'diff.close':
        return this.closeDiff((payload as HostToEditor['diff.close']).docId);
      case 'response':
        // The bridge takes answers to the page's requests before this.
        throw new EditorError('bad_payload', 'a response is not a command');
      default: {
        const unreachable: never = type;
        throw new EditorError('unknown_type', `unhandled type ${String(unreachable)}`);
      }
    }
  }

  // ------------------------------------------------------------ host commands

  configure(p: ConfigurePayload): void {
    this.config = {
      palette: p.palette ?? this.config.palette,
      fontSize: p.fontSize ?? this.config.fontSize,
      lineWrapping: p.lineWrapping ?? this.config.lineWrapping,
      tabSize: p.tabSize ?? this.config.tabSize,
    };
    this.configGen += 1;
    const entry = this.active();
    if (entry) {
      this.reconfigure(entry);
    } else {
      this.view.setState(this.idleState());
    }
    // A two-column diff is built from the appearance: rebuild it with the new one.
    this.remountSplit();
  }

  open(p: DocOpenPayload): void {
    if (this.docs.has(p.docId)) throw new EditorError('doc_exists', `document ${p.docId} is already open`);
    const entry: DocEntry = {
      id: p.docId,
      state: EditorState.create(),
      version: p.version,
      language: p.language,
      contributed: p.contributedLanguage ?? null,
      readOnly: p.readOnly ?? false,
      configGen: this.configGen,
      scroll: null,
      pendingScrollTop: p.scrollTop ?? null,
      history: null,
      recent: [],
      diff: null,
    };
    entry.state = EditorState.create({
      doc: p.text,
      selection: clampSelection(p.selection, p.text.length),
      extensions: this.docExtensions(entry),
    });
    this.docs.set(p.docId, entry);
    if (p.activate ?? true) this.activate(p.docId);
  }

  activate(docId: string): void {
    const entry = this.require(docId);
    if (this.activeId === docId) return;
    // A two-column diff belongs to the document under it: another document
    // coming into the editor ends it (Phase 7 W5).
    this.dropSplitUnless(docId);
    this.deactivateCurrent();
    this.activeId = docId;
    this.view.setState(entry.state);
    if (entry.configGen !== this.configGen) this.reconfigure(entry);
    if (entry.scroll) {
      this.view.dispatch({ effects: entry.scroll });
      entry.scroll = null;
    } else if (entry.pendingScrollTop !== null) {
      const top = entry.pendingScrollTop;
      entry.pendingScrollTop = null;
      this.view.requestMeasure({
        read: () => null,
        write: () => {
          this.view.scrollDOM.scrollTop = top;
        },
      });
    }
    this.applySearch();
    this.emitHistory(entry, true);
  }

  close(docId: string): void {
    this.require(docId);
    this.batcher.flush(docId);
    if (this.split?.docId === docId) this.unmountSplit();
    if (this.activeId === docId) {
      this.flushViewState();
      this.activeId = null;
      this.view.setState(this.idleState());
    }
    this.docs.delete(docId);
  }

  /**
   * Replaces a document's text with the host's (recovery, external change).
   * Unsent edits are discarded and the undo history restarts; the host
   * flushes first when it wants them. With [baseVersion] (Phase 3 W5: the
   * file changed outside the app) nothing typed is replaced: a document at
   * another version, or with edits not sent yet, is refused (`stale`) and
   * stays as it is.
   */
  replace(docId: string, text: string, version: number, baseVersion?: number): void {
    const entry = this.require(docId);
    if (baseVersion !== undefined && (entry.version !== baseVersion || this.batcher.hasPending(docId))) {
      throw new EditorError('stale', `document ${docId} is at version ${entry.version}, not ${baseVersion}`);
    }
    this.batcher.discard(docId);
    const isActive = this.activeId === docId;
    const current = isActive ? this.view.state : entry.state;
    const { anchor, head } = current.selection.main;
    entry.version = version;
    entry.history = null;
    entry.recent = [];
    entry.configGen = this.configGen;
    entry.state = EditorState.create({
      doc: text,
      selection: clampSelection({ anchor, head }, text.length),
      extensions: this.docExtensions(entry),
    });
    if (isActive) {
      const scroll = this.view.scrollSnapshot();
      this.view.setState(entry.state);
      this.view.dispatch({ effects: scroll });
      this.applySearch();
      this.emitHistory(entry, true);
    }
  }

  /**
   * Highlights a document as [language] from now on. Text, selection and
   * undo history stay: only the language extension is swapped.
   */
  setLanguage(docId: string, language: LanguageId, contributed: string | null = null): void {
    const entry = this.require(docId);
    if (entry.language === language && entry.contributed === contributed) return;
    entry.language = language;
    entry.contributed = contributed;
    this.reconfigureLanguage(entry);
    if (this.split?.docId === docId) this.remountSplit();
  }

  /**
   * What the enabled extensions contribute (Phase 8 W3): snippets, the
   * keys they were given, and the languages they colour.
   *
   * Everything arrives whole, so the page can simply forget what it had.
   * Every open document is reconfigured, not only the active one: a
   * keymap must work in the tab the user switches to next, and a document
   * opened under a language an extension has just stopped contributing
   * has to go back to plain text rather than keep a parser nothing
   * supports any more.
   */
  setContributions(p: ContributionsPayload): void {
    this.contributedLanguages = new Map(p.languages.map((language) => [language.key, language]));
    this.contributedKeys = p.keymap.map((binding) => ({
      key: binding.key,
      run: () => this.runContributed(binding.command),
      preventDefault: true,
    }));
    this.language.setSnippets(p.snippets);
    const keys = this.keysSlot.reconfigure(Prec.highest(keymap.of(this.contributedKeys)));
    for (const entry of this.docs.values()) {
      const effects = [keys, ...this.languageEffects(entry)];
      if (this.activeId === entry.id) {
        this.view.dispatch({ effects });
      } else {
        entry.state = entry.state.update({ effects }).state;
      }
    }
    if (this.split !== null) this.remountSplit();
  }

  /** Runs what a contributed key is bound to: an app shortcut, or a command. */
  private runContributed(command: AppShortcut | EditorCommand): boolean {
    if ((APP_SHORTCUTS as readonly string[]).includes(command)) {
      this.shortcut(command as AppShortcut);
      return true;
    }
    // Only with a document under it: a key cannot reach an idle page, but
    // a host that sent one anyway gets a quiet no rather than a throw.
    if (this.activeId === null) return false;
    return this.exec(command as EditorCommand);
  }

  /** What colours [entry]: a contributed language, or a built-in one. */
  private languageFor(entry: DocEntry): Extension {
    const contributed = entry.contributed === null ? undefined : this.contributedLanguages.get(entry.contributed);
    // A key the page does not know is not an error: the extension may have
    // been switched off while the document stayed open, and plain text is
    // the honest fallback.
    return contributed === undefined ? languageExtension(entry.language) : languageExtensionOf(contributed);
  }

  private languageEffects(entry: DocEntry): StateEffect<unknown>[] {
    return [
      this.languageSlot.reconfigure(this.languageFor(entry)),
      this.featuresSlot.reconfigure(this.language.extensions(entry.language, this.snippetKey(entry))),
    ];
  }

  private reconfigureLanguage(entry: DocEntry): void {
    const effects = this.languageEffects(entry);
    if (this.activeId === entry.id) {
      this.view.dispatch({ effects });
    } else {
      entry.state = entry.state.update({ effects }).state;
    }
  }

  /** Which snippets a document gets: its contributed language's, or its own. */
  private snippetKey(entry: DocEntry): string {
    if (entry.contributed === null) return entry.language;
    const contributed = this.contributedLanguages.get(entry.contributed);
    return contributed === undefined ? entry.language : contributed.spec.name;
  }

  /** Sends pending edits now (all documents when [docId] is omitted). */
  flush(docId?: string): void {
    if (docId === undefined) {
      this.batcher.flushAll();
    } else {
      this.require(docId);
      this.batcher.flush(docId);
    }
    this.flushViewState();
  }

  snapshot(docId: string): SnapshotResult {
    const entry = this.require(docId);
    this.batcher.flush(docId);
    const active = this.activeId === docId;
    const state = active ? this.view.state : entry.state;
    const { anchor, head } = state.selection.main;
    const result: SnapshotResult = { docId, text: state.doc.toString(), version: entry.version, selection: { anchor, head } };
    if (active) result.scrollTop = Math.max(0, this.view.scrollDOM.scrollTop);
    return result;
  }

  /** Inserts [text] at every cursor, replacing selections (symbol toolbar). */
  insert(text: string, cursorOffset?: number): boolean {
    this.requireActive();
    const state = this.view.state;
    if (state.readOnly) return false;
    const offset = Math.min(cursorOffset ?? text.length, text.length);
    this.view.dispatch(
      state.changeByRange((range) => ({
        changes: { from: range.from, to: range.to, insert: text },
        range: EditorSelection.cursor(range.from + offset),
      })),
      { userEvent: 'input.toolbar', scrollIntoView: true },
    );
    return true;
  }

  exec(command: EditorCommand): boolean {
    this.requireActive();
    const head = this.view.state.selection.main.head;
    switch (command) {
      case 'openSearch':
        return this.openSearch();
      case 'closeSearch':
        return this.closeSearch();
      case 'goToDefinition':
        return this.language.goToDefinition(this.view, head);
      case 'renameSymbol':
        return this.language.renameSymbol(this.view, head);
      case 'showHover':
        return this.language.openMenuAt(this.view, head);
      default:
        return COMMANDS[command](this.view);
    }
  }

  /**
   * Shows [items], the host's diagnostics for [docId] at [version], in place
   * of the ones before (Phase 6 W5). They are mapped through the edits made
   * since: those sent after [version], and those not sent yet. A version the
   * document can no longer map from is refused (`stale`); the host's next
   * set, for a newer version, follows.
   */
  setDiagnostics(docId: string, version: number, items: DiagnosticItem[]): void {
    const entry = this.require(docId);
    const since = this.changesSince(entry, version);
    if (since === undefined) {
      throw new EditorError('stale', `document ${docId} cannot map diagnostics from version ${version}`);
    }
    const isActive = this.activeId === docId;
    const state = isActive ? this.view.state : entry.state;
    const baseLength = since ? since.length : state.doc.length;
    const clamp = (n: number) => Math.min(n, baseLength);
    const diagnostics = items.map((item) => {
      const from = since ? since.mapPos(clamp(item.from), 1) : clamp(item.from);
      const to = since ? since.mapPos(clamp(item.to), -1) : clamp(item.to);
      return toLintDiagnostic(item, from, Math.max(from, to));
    });
    const spec = setDiagnostics(state, diagnostics);
    if (isActive) {
      this.view.dispatch(spec);
    } else {
      entry.state = entry.state.update(spec).state;
    }
  }

  /**
   * Replaces one extension's decorations in a document (Phase 8 W5). A range
   * that is backwards is refused; one past the end is clamped to it.
   */
  setExtensionDecorations(docId: string, owner: string, ranges: DecorationRange[]): void {
    const entry = this.require(docId);
    for (const range of ranges) {
      if (range.to < range.from) throw new EditorError('bad_payload', `a decoration from ${range.from} ends before it`);
    }
    const spec = setOwnerDecorations.of({ owner, ranges });
    if (this.activeId === docId) {
      this.view.dispatch({ effects: spec });
    } else {
      entry.state = entry.state.update({ effects: spec }).state;
    }
  }

  /**
   * Applies edits to open documents (Phase 6 W5: a rename), each document's
   * as one undoable change. All or nothing: every document must still be at
   * its base version with no edits waiting, and every edit inside it, or
   * nothing changes. The changes go to the host (`doc.changed`) before the
   * answer, so the host has them when it hears the rename is done.
   */
  applyEdits(documents: DocumentEdits[]): void {
    const seen = new Set<string>();
    for (const d of documents) {
      const entry = this.require(d.docId);
      if (seen.has(d.docId)) throw new EditorError('bad_payload', `document ${d.docId} is listed twice`);
      seen.add(d.docId);
      if (entry.version !== d.baseVersion || this.batcher.hasPending(d.docId)) {
        throw new EditorError('stale', `document ${d.docId} is at version ${entry.version}, not ${d.baseVersion}`);
      }
      if (entry.readOnly) throw new EditorError('bad_payload', `document ${d.docId} is read-only`);
      const length = (this.activeId === d.docId ? this.view.state : entry.state).doc.length;
      let end = 0;
      for (const edit of d.edits) {
        if (edit.from < end || edit.to < edit.from || edit.to > length) {
          throw new EditorError('bad_payload', `document ${d.docId}: edits must be sorted, apart and inside the text`);
        }
        end = edit.to;
      }
    }
    for (const d of documents) {
      if (d.edits.length === 0) continue;
      const entry = this.require(d.docId);
      const spec = {
        changes: d.edits.map((edit) => ({ from: edit.from, to: edit.to, insert: edit.insert })),
        annotations: [isolateHistory.of('full'), Transaction.userEvent.of('edit.rename')],
      };
      if (this.activeId === d.docId) {
        this.view.dispatch(spec);
      } else {
        const tr = entry.state.update(spec);
        entry.state = tr.state;
        this.batcher.add(d.docId, tr.changes);
      }
      this.batcher.flush(d.docId);
    }
  }

  // --------------------------------------------------------- diffs (Phase 7 W5)

  /**
   * Shows [p.docId] against [p.original], the older text (the index, the
   * last commit, a commit's parent).
   *
   * `inline` adds the unified merge extension to the document's own state:
   * one column, the removed lines drawn above the ones that replaced them,
   * and *Revert this change* on each change. Reverting is an ordinary edit
   * of the document, so the host hears it as a change set and the user can
   * undo it.
   *
   * `split` puts the older text beside the document in a second view, which
   * only a read-only document may ask for: a document the user can edit is
   * never moved out of its own editor, because that would restart its undo
   * history and its change sets. Opening a diff on a document showing one
   * replaces it.
   */
  openDiff(p: DiffOpenPayload): DiffResult {
    const entry = this.require(p.docId);
    if (p.mode === 'split' && !entry.readOnly) {
      throw new EditorError('bad_payload', `a split diff needs a read-only document, and ${p.docId} is editable`);
    }
    this.closeDiff(p.docId);
    entry.diff = { original: p.original, mode: p.mode };
    if (p.mode === 'inline') {
      this.reconfigureDiff(entry);
      return { mode: 'inline', chunks: chunkCount(this.stateOf(entry)) };
    }
    if (this.activeId !== p.docId) this.activate(p.docId);
    return { mode: 'split', chunks: this.mountSplit(entry).chunks };
  }

  /** Stops showing [docId]'s diff; a document showing none is untouched. */
  closeDiff(docId: string): void {
    const entry = this.require(docId);
    if (entry.diff === null) return;
    const wasSplit = entry.diff.mode === 'split';
    entry.diff = null;
    if (wasSplit) {
      this.unmountSplit();
    } else {
      this.reconfigureDiff(entry);
    }
  }

  gotoLine(line: number, column?: number): { line: number; position: number } {
    this.requireActive();
    const doc = this.view.state.doc;
    const target = doc.line(Math.min(Math.max(1, line), doc.lines));
    const position = Math.min(target.from + (column ?? 1) - 1, target.to);
    this.view.dispatch({
      selection: { anchor: position },
      effects: EditorView.scrollIntoView(position, { y: 'center' }),
      userEvent: 'select',
    });
    return { line: target.number, position };
  }

  /**
   * Opens the search session with [p], or updates it. It stays open, in
   * this document and every one activated later, until the host closes it
   * (`closeSearch`) or the user presses Escape in the editor.
   */
  setSearch(p: SearchPayload): { valid: boolean } {
    this.requireActive();
    this.searchSpec = { ...p };
    const query = searchQueryFor(p);
    this.view.dispatch({ effects: [setSearchQuery.of(query), setSearchOpen.of(true)] });
    return { valid: query.valid };
  }

  /** Flushes pending edits, then tells the host about an app shortcut. */
  shortcut(shortcut: AppShortcut): void {
    this.flush();
    this.options.emit('app.shortcut', { shortcut });
  }

  destroy(): void {
    this.flush();
    if (this.searchStateTimer !== null) this.scheduler.clear(this.searchStateTimer);
    this.searchStateTimer = null;
    this.unmountSplit();
    this.view.destroy();
  }

  // ---------------------------------------------------------------- internals

  /**
   * The edits since [version]: the batches sent after it and those not sent
   * yet; null when there are none, undefined when [version] is too old to
   * map from (or newer than the document).
   */
  private changesSince(entry: DocEntry, version: number): ChangeSet | null | undefined {
    if (version > entry.version) return undefined;
    let since: ChangeSet | null = null;
    if (version < entry.version) {
      const first = entry.recent.findIndex((batch) => batch.version === version + 1);
      if (first < 0) return undefined;
      for (const batch of entry.recent.slice(first)) since = since ? since.compose(batch.changes) : batch.changes;
    }
    const pending = this.batcher.pendingChanges(entry.id);
    if (pending) since = since ? since.compose(pending) : pending;
    return since;
  }

  private active(): DocEntry | null {
    return this.activeId === null ? null : (this.docs.get(this.activeId) ?? null);
  }

  private require(docId: string): DocEntry {
    const entry = this.docs.get(docId);
    if (!entry) throw new EditorError('unknown_doc', `no open document ${docId}`);
    return entry;
  }

  private requireActive(): DocEntry {
    const entry = this.active();
    if (!entry) throw new EditorError('no_active_doc', 'no document is active');
    return entry;
  }

  private deactivateCurrent(): void {
    const prev = this.active();
    if (!prev) return;
    this.batcher.flush(prev.id);
    this.flushViewState();
    // A document out of view holds no session; activation brings it back.
    if (isSearchOpen(this.view.state)) {
      this.view.dispatch({ effects: setSearchOpen.of(false), annotations: quietSearch.of(true) });
    }
    prev.state = this.view.state;
    prev.scroll = this.view.scrollSnapshot();
  }

  /** The live state of [entry]: the view's while it is active. */
  private stateOf(entry: DocEntry): EditorState {
    return this.activeId === entry.id ? this.view.state : entry.state;
  }

  /** The unified diff extension for [entry], empty unless it shows one. */
  private diffExtension(entry: DocEntry): Extension {
    return entry.diff !== null && entry.diff.mode === 'inline' ? inlineDiff(entry.diff.original, !entry.readOnly) : [];
  }

  /** Puts [entry]'s diff extension in, or takes it out, live or stored. */
  private reconfigureDiff(entry: DocEntry): void {
    const effects = this.diffSlot.reconfigure(this.diffExtension(entry));
    if (this.activeId === entry.id) {
      this.view.dispatch({ effects });
    } else {
      entry.state = entry.state.update({ effects }).state;
    }
  }

  /** Shows the two-column diff of [entry], hiding the main view under it. */
  private mountSplit(entry: DocEntry): SplitDiff {
    const diff = entry.diff;
    if (diff === null) throw new EditorError('internal', `document ${entry.id} has no diff`);
    this.unmountSplit();
    const view = new SplitDiff({
      parent: this.splitParent,
      original: diff.original,
      text: this.stateOf(entry).doc.toString(),
      extensions: [
        lineNumbers(),
        highlightSpecialChars(),
        languageExtension(entry.language),
        ...this.configExtensions(),
        EditorView.contentAttributes.of({ 'aria-label': 'Diff' }),
      ],
    });
    this.split = { docId: entry.id, view };
    this.view.dom.style.display = 'none';
    this.splitParent.style.display = '';
    return view;
  }

  /** Ends a two-column diff unless it belongs to [docId], and forgets it. */
  private dropSplitUnless(docId: string): void {
    const open = this.split;
    if (open === null || open.docId === docId) return;
    const entry = this.docs.get(open.docId);
    if (entry !== undefined) entry.diff = null;
    this.unmountSplit();
  }

  /** Takes the two-column diff down and brings the main view back. */
  private unmountSplit(): void {
    if (this.split === null) return;
    this.split.view.destroy();
    this.split = null;
    this.splitParent.style.display = 'none';
    this.view.dom.style.display = '';
    this.view.requestMeasure();
  }

  /** Rebuilds a two-column diff after the appearance or language changed. */
  private remountSplit(): void {
    const open = this.split;
    if (open === null) return;
    const entry = this.docs.get(open.docId);
    if (entry === undefined || entry.diff === null) {
      this.unmountSplit();
      return;
    }
    this.mountSplit(entry);
  }

  private reconfigure(entry: DocEntry): void {
    entry.configGen = this.configGen;
    const c = this.config;
    this.view.dispatch({
      effects: [
        this.themeSlot.reconfigure([forgeTheme(c.palette), diffTheme(c.palette)]),
        this.fontSlot.reconfigure(fontSizeTheme(c.fontSize)),
        this.wrapSlot.reconfigure(c.lineWrapping ? EditorView.lineWrapping : []),
        this.tabSlot.reconfigure(EditorState.tabSize.of(c.tabSize)),
      ],
    });
  }

  private configExtensions(): Extension[] {
    const c = this.config;
    return [
      this.themeSlot.of([forgeTheme(c.palette), diffTheme(c.palette)]),
      this.fontSlot.of(fontSizeTheme(c.fontSize)),
      this.wrapSlot.of(c.lineWrapping ? EditorView.lineWrapping : []),
      this.tabSlot.of(EditorState.tabSize.of(c.tabSize)),
    ];
  }

  /** Shown while no document is open: empty and not editable. */
  private idleState(): EditorState {
    return EditorState.create({ doc: '', extensions: [...this.configExtensions(), editableExtension(true)] });
  }

  private docExtensions(entry: DocEntry): Extension[] {
    return [
      docIdFacet.of(entry.id),
      lineNumbers(),
      highlightActiveLineGutter(),
      highlightSpecialChars(),
      history(),
      foldGutter(),
      drawSelection(),
      dropCursor(),
      EditorState.allowMultipleSelections.of(true),
      indentOnInput(),
      bracketMatching(),
      closeBrackets(),
      rectangularSelection(),
      cursorLineHighlight(),
      extensionDecorations(),
      highlightSelectionMatches(),
      searchSession(),
      keymap.of([
        ...this.appKeymap(),
        ...this.searchKeymap(),
        ...closeBracketsKeymap,
        ...defaultKeymap,
        ...historyKeymap,
        ...foldKeymap,
        // CodeMirror's indentWithTab, but Tab at a cursor inserts spaces.
        { key: 'Tab', run: insertIndent, shift: indentLess },
      ]),
      this.languageSlot.of(this.languageFor(entry)),
      // Phase 6 W5: completion, diagnostics, the symbol menu.
      this.featuresSlot.of(this.language.extensions(entry.language, this.snippetKey(entry))),
      // Phase 8 W3: the keys the extensions were given, above everything
      // the page binds itself — the host already refused the keys the
      // system owns and resolved the rest.
      this.keysSlot.of(Prec.highest(keymap.of(this.contributedKeys))),
      // Phase 7 W5: the unified diff, when this document shows one.
      this.diffSlot.of(this.diffExtension(entry)),
      this.editableSlot.of(editableExtension(entry.readOnly)),
      ...this.configExtensions(),
      // Code is not prose: keep the IME from autocorrecting or capitalising.
      EditorView.contentAttributes.of({
        autocorrect: 'off',
        autocapitalize: 'off',
        spellcheck: 'false',
        autocomplete: 'off',
        'aria-label': 'Code editor',
      }),
      EditorView.updateListener.of((update) => this.onUpdate(update)),
      EditorView.domEventHandlers({
        compositionstart: () => {
          this.setComposing(true);
          return false;
        },
        compositionend: () => {
          this.setComposing(false);
          return false;
        },
      }),
    ];
  }

  private appKeymap(): KeyBinding[] {
    const fire = (shortcut: AppShortcut) => () => {
      this.shortcut(shortcut);
      return true;
    };
    return [
      { key: 'Mod-s', run: fire('save'), preventDefault: true },
      { key: 'Mod-Shift-s', run: fire('saveAs'), preventDefault: true },
      { key: 'Mod-Shift-p', run: fire('palette'), preventDefault: true },
      { key: 'F1', run: fire('palette'), preventDefault: true },
      { key: 'Mod-w', run: fire('closeTab'), preventDefault: true },
      { key: 'Ctrl-Tab', run: fire('nextTab'), preventDefault: true },
      { key: 'Ctrl-Shift-Tab', run: fire('previousTab'), preventDefault: true },
      { key: 'Mod-n', run: fire('newFile'), preventDefault: true },
      // The app's find bar and go-to-line prompt, with VS Code's keys.
      { key: 'Mod-f', run: fire('find'), preventDefault: true },
      { key: 'Mod-h', run: fire('replace'), preventDefault: true },
      { key: 'Mod-g', run: fire('gotoLine'), preventDefault: true },
      // The app's Go to File (Phase 3 W4).
      { key: 'Mod-p', run: fire('goToFile'), preventDefault: true },
      // The Problems sheet (Phase 6 W5), with VS Code's key.
      { key: 'Mod-Shift-m', run: fire('problems'), preventDefault: true },
    ];
  }

  /** CodeMirror's search keys, minus the ones that would open its panel. */
  private searchKeymap(): KeyBinding[] {
    return [
      { key: 'F3', run: COMMANDS.findNext, shift: COMMANDS.findPrevious, preventDefault: true },
      { key: 'Mod-d', run: selectNextOccurrence, preventDefault: true },
      { key: 'Mod-Shift-l', run: selectSelectionMatches },
      // Escape ends an open session (the app closes its bar); otherwise it
      // falls through to CodeMirror's own Escape.
      { key: 'Escape', run: () => this.searchSpec !== null && this.closeSearch() },
    ];
  }

  private onUpdate(update: ViewUpdate): void {
    const docId = update.state.facet(docIdFacet);
    if (docId === '' || docId !== this.activeId) return;
    const entry = this.docs.get(docId);
    if (!entry) return;
    if (update.docChanged) this.batcher.add(docId, update.changes);
    this.emitHistory(entry, false);
    if (update.docChanged || update.selectionSet) this.scheduleViewState();
    const searchMoved = isSearchOpen(update.state) && (update.docChanged || update.selectionSet);
    if (
      (searchMoved || sessionChanged(update)) &&
      !update.transactions.some((tr) => tr.annotation(quietSearch) === true)
    ) {
      this.scheduleSearchState();
    }
    if (update.focusChanged) {
      const focused = update.view.hasFocus;
      this.options.emit('editor.focus', { focused });
      if (!focused) {
        this.batcher.flush(docId);
        this.flushViewState();
      }
    }
  }

  private emitChanges(docId: string, changes: ChangeSet): void {
    const entry = this.docs.get(docId);
    if (!entry) return;
    const baseVersion = entry.version;
    entry.version += 1;
    entry.recent.push({ version: entry.version, changes });
    if (entry.recent.length > RECENT_BATCHES) entry.recent.shift();
    this.options.emit('doc.changed', {
      docId,
      baseVersion,
      version: entry.version,
      lengthBefore: changes.length,
      lengthAfter: changes.newLength,
      changes: changes.toJSON() as ChangeSetJson,
    });
  }

  private emitHistory(entry: DocEntry, force: boolean): void {
    const state = this.view.state;
    const canUndo = undoDepth(state) > 0;
    const canRedo = redoDepth(state) > 0;
    const last = entry.history;
    if (!force && last && last.canUndo === canUndo && last.canRedo === canRedo) return;
    entry.history = { canUndo, canRedo };
    this.options.emit('editor.history', { docId: entry.id, canUndo, canRedo });
  }

  private scheduleViewState(): void {
    if (this.viewStateTimer !== null || this.activeId === null) return;
    this.viewStateTimer = this.scheduler.set(() => {
      this.viewStateTimer = null;
      this.emitViewState();
    }, this.viewStateDelayMs);
  }

  private flushViewState(): void {
    if (this.viewStateTimer === null) return;
    this.scheduler.clear(this.viewStateTimer);
    this.viewStateTimer = null;
    this.emitViewState();
  }

  private emitViewState(): void {
    const entry = this.active();
    if (!entry) return;
    const { anchor, head } = this.view.state.selection.main;
    this.options.emit('doc.viewState', {
      docId: entry.id,
      selection: { anchor, head },
      scrollTop: Math.max(0, this.view.scrollDOM.scrollTop),
    });
  }

  /** Opens the session with the document's current query. */
  private openSearch(): boolean {
    const query = getSearchQuery(this.view.state);
    this.searchSpec = {
      query: query.search,
      caseSensitive: query.caseSensitive,
      regexp: query.regexp,
      wholeWord: query.wholeWord,
      replace: query.replace,
    };
    this.view.dispatch({ effects: setSearchOpen.of(true) });
    return true;
  }

  /** Ends the session; the host hears `open: false`. */
  private closeSearch(): boolean {
    const wasOpen = this.searchSpec !== null;
    this.searchSpec = null;
    if (!isSearchOpen(this.view.state)) return wasOpen;
    this.view.dispatch({ effects: setSearchOpen.of(false) });
    return true;
  }

  /** Carries an open session into the document just put in view. */
  private applySearch(): void {
    if (this.searchSpec === null) return;
    this.view.dispatch({
      effects: [setSearchQuery.of(searchQueryFor(this.searchSpec)), setSearchOpen.of(true)],
    });
  }

  private scheduleSearchState(): void {
    if (this.searchStateTimer !== null || this.activeId === null) return;
    this.searchStateTimer = this.scheduler.set(() => {
      this.searchStateTimer = null;
      this.emitSearchState();
    }, this.searchStateDelayMs);
  }

  /** Reports the active document's session, counted when it fires. */
  private emitSearchState(): void {
    const entry = this.active();
    if (!entry) return;
    const state = this.view.state;
    const open = isSearchOpen(state);
    const count = open ? countMatches(state) : { matches: 0, current: 0, capped: false };
    this.options.emit('search.state', { docId: entry.id, open, valid: getSearchQuery(state).valid, ...count });
  }

  private setComposing(composing: boolean): void {
    if (this.composing === composing) return;
    this.composing = composing;
    if (this.activeId !== null) this.options.emit('ime.composition', { docId: this.activeId, composing });
  }
}
