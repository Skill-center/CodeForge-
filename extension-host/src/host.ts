/**
 * The extension host (Phase 8 W5, ADR-0017): one process for every enabled
 * extension. It holds each extension's code, the commands and views it
 * registered and the file watches it set, and it runs them when the app
 * asks. Everything an extension asks of the app goes out as an `api.call`;
 * the app decides whether a grant covers it.
 *
 * It is not a sandbox. An extension runs in this process, as the app's own
 * user (EXTENSION_API §7); the app stops a wedged or runaway host with its
 * whole process group, and the checks that matter are the app's.
 */
import {
  type ApiMethod,
  checkLine,
  checkParams,
  commandId,
  type Envelope,
  encode,
  type ErrorCode,
  DECORATION_TONES,
  type FileEventKind,
  isJson,
  type Json,
  MAX_COMMANDS,
  MAX_ERROR_CHARS,
  MAX_LINE_CHARS,
  MAX_VIEWS,
  MAX_WATCHES,
  PROTOCOL_VERSION,
  RESPONSE_TYPE,
  viewId,
  viewValueProblem,
} from './protocol';

/** A failure the host reports to the app with a protocol code. */
export class HostError extends Error {
  constructor(
    readonly code: ErrorCode,
    message: string,
  ) {
    super(message);
  }
}

/** The app refused or failed an API call an extension made. */
export class ApiError extends HostError {}

/** One file change an extension is told about. */
export interface FileEvent {
  readonly path: string;
  readonly kind: FileEventKind;
}

/** The object an extension's code is given: the v1 API and nothing else. */
export interface Context {
  readonly commands: {
    /** Registers a command; only while the extension activates. */
    register(id: string, handler: () => unknown): void;
    /** Runs one of this extension's own commands. */
    execute(id: string): Promise<Json | undefined>;
  };
  readonly views: {
    /** Registers a view; its provider answers `{lines}`. Only while the extension activates. */
    register(id: string, provider: () => unknown): void;
  };
  readonly ui: {
    notify(message: string): Promise<Json | undefined>;
    statusBar(text: string): Promise<Json | undefined>;
    /** Shows a picker; resolves with the chosen item's value, or null when dismissed. */
    quickPick(title: string, items: Array<{ label: string; value: string }>): Promise<Json | undefined>;
  };
  readonly workspace: {
    readFile(path: string): Promise<Json | undefined>;
    list(path: string): Promise<Json | undefined>;
    /** Watches the project for files matching [glob]; resolves once the app is watching. */
    onChange(glob: string, handler: (event: FileEvent) => unknown): Promise<Json | undefined>;
  };
  readonly editor: {
    insert(text: string): Promise<Json | undefined>;
    selection(): Promise<Json | undefined>;
    /** Shows ranges under a tone; a later call replaces these. An empty list clears them. */
    decorate(ranges: Array<{ from: number; to: number; tone: (typeof DECORATION_TONES)[number] }>): Promise<Json | undefined>;
  };
  readonly storage: {
    get(key: string): Promise<Json | undefined>;
    set(key: string, value: Json): Promise<Json | undefined>;
  };
}

type Handler = () => unknown;
type WatchHandler = (event: FileEvent) => unknown;

type ExtensionState = 'loaded' | 'activating' | 'active';

interface ExtensionRecord {
  readonly id: string;
  readonly source: string;
  state: ExtensionState;
  readonly commands: Map<string, Handler>;
  readonly views: Map<string, Handler>;
  readonly watchers: Map<string, WatchHandler>;
}

interface PendingCall {
  readonly extensionId: string;
  readonly resolve: (value: Json | undefined) => void;
  readonly reject: (error: ApiError) => void;
}

const MAX_ID = 2 ** 31 - 1;

function truncate(message: string): string {
  return message.length <= MAX_ERROR_CHARS ? message : `${message.slice(0, MAX_ERROR_CHARS - 1)}…`;
}

function describe(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

/** The id a bad line should be answered under: its own, or 1 when it has none. */
function idOf(line: string): number {
  try {
    const raw: unknown = JSON.parse(line);
    if (typeof raw === 'object' && raw !== null && !Array.isArray(raw)) {
      const id = (raw as { id?: unknown }).id;
      if (typeof id === 'number' && Number.isInteger(id) && id >= 1 && id <= MAX_ID) return id;
    }
  } catch {
    // Not JSON: there is no id to answer under.
  }
  return 1;
}

export class ExtensionHost {
  private readonly extensions = new Map<string, ExtensionRecord>();
  private readonly pending = new Map<number, PendingCall>();
  private nextId = 1;

  constructor(private readonly write: (line: string) => void) {}

  /** Handles one line from the app. Never throws. */
  receive(line: string): void {
    const checked = checkLine(line, 'app');
    if (!checked.ok) {
      this.reply(idOf(line), { ok: false, error: { code: checked.code, message: truncate(checked.message) } });
      return;
    }
    const message = checked.message;
    if (message.type === RESPONSE_TYPE) {
      this.answer(message);
      return;
    }
    void this.dispatch(message);
  }

  /** Extensions loaded, active or not. */
  get loadedCount(): number {
    return this.extensions.size;
  }

  /** Calls the app's API for [extensionId]; resolves with its value. */
  callApi(extensionId: string, method: ApiMethod, params: Record<string, unknown>): Promise<Json | undefined> {
    const problem = checkParams(method, params);
    if (problem !== null) return Promise.reject(new ApiError('bad_payload', problem));
    const id = this.nextId;
    this.nextId = this.nextId >= MAX_ID ? 1 : this.nextId + 1;
    return new Promise<Json | undefined>((resolve, reject) => {
      this.pending.set(id, { extensionId, resolve, reject });
      this.write(encode({ v: PROTOCOL_VERSION, id, type: 'api.call', payload: { extensionId, method, params } }));
    });
  }

  private async dispatch(message: Envelope): Promise<void> {
    try {
      const value = await this.run(message);
      this.reply(message.id, value === undefined ? { ok: true } : { ok: true, value });
    } catch (error) {
      const failure =
        error instanceof HostError ? error : new HostError('internal', `the host failed: ${describe(error)}`);
      this.reply(message.id, { ok: false, error: { code: failure.code, message: truncate(failure.message) } });
    }
  }

  private async run(message: Envelope): Promise<Json | undefined> {
    const payload = message.payload;
    switch (message.type) {
      case 'ext.ping':
        return { protocol: PROTOCOL_VERSION, extensions: this.extensions.size };
      case 'ext.load':
        return this.load(payload.extensionId as string, payload.source as string);
      case 'ext.activate':
        return this.activate(payload.extensionId as string);
      case 'ext.command':
        return this.command(payload.extensionId as string, payload.commandId as string);
      case 'ext.view':
        return this.view(payload.extensionId as string, payload.viewId as string);
      case 'ext.event':
        return this.fileEvent(
          payload.extensionId as string,
          payload.glob as string,
          payload.path as string,
          payload.kind as FileEventKind,
        );
      case 'ext.unload':
        this.unload(payload.extensionId as string);
        return undefined;
      default:
        throw new HostError('unknown_type', `no handler for ${message.type}`);
    }
  }

  private load(id: string, source: string): undefined {
    if (this.extensions.has(id)) throw new HostError('already_loaded', `${id} is already loaded`);
    this.extensions.set(id, {
      id,
      source,
      state: 'loaded',
      commands: new Map(),
      views: new Map(),
      watchers: new Map(),
    });
    return undefined;
  }

  /**
   * Runs the extension's code once; its top level registers its commands,
   * views and watches. The code may await (a watch is confirmed by the app
   * before it is used), so activation is asynchronous.
   */
  private async activate(id: string): Promise<Json> {
    const record = this.require(id);
    if (record.state === 'active') return this.activationOf(record);
    if (record.state === 'activating') throw new HostError('internal', `${id} is already activating`);
    record.state = 'activating';
    try {
      // The source is the extension's own script, run as the body of an async
      // function with the v1 API as its one parameter. Strict mode, as the
      // package's code is written.
      const body = new Function('codeforge', `"use strict";\nreturn (async () => {\n${record.source}\n})();`) as (
        api: Context,
      ) => Promise<void>;
      await body(this.contextFor(record));
    } catch (error) {
      this.forgetRegistrations(record);
      record.state = 'loaded';
      throw new HostError('activation_failed', truncate(describe(error)));
    }
    record.state = 'active';
    return this.activationOf(record);
  }

  private activationOf(record: ExtensionRecord): Json {
    return { commands: [...record.commands.keys()], views: [...record.views.keys()] };
  }

  private async command(id: string, commandIdValue: string): Promise<Json | undefined> {
    return this.runCommand(this.require(id), commandIdValue);
  }

  private async runCommand(record: ExtensionRecord, commandIdValue: string): Promise<Json | undefined> {
    if (record.state !== 'active') throw new HostError('not_active', `${record.id} is not active`);
    const handler = record.commands.get(commandIdValue);
    if (handler === undefined) {
      throw new HostError('unknown_command', `${record.id} has no command ${commandIdValue}`);
    }
    let result: unknown;
    try {
      result = await handler();
    } catch (error) {
      throw new HostError('handler_failed', truncate(describe(error)));
    }
    if (result === undefined) return undefined;
    if (!isJson(result)) throw new HostError('handler_failed', 'the command returned a value that is not JSON');
    const size = JSON.stringify(result).length;
    if (size + 64 > MAX_LINE_CHARS) throw new HostError('too_large', 'the command returned more than a message can carry');
    return result;
  }

  /** The lines of one view, as its provider draws them now. */
  private async view(id: string, viewIdValue: string): Promise<Json> {
    const record = this.require(id);
    if (record.state !== 'active') throw new HostError('not_active', `${id} is not active`);
    const provider = record.views.get(viewIdValue);
    if (provider === undefined) throw new HostError('unknown_view', `${id} has no view ${viewIdValue}`);
    let result: unknown;
    try {
      result = await provider();
    } catch (error) {
      throw new HostError('handler_failed', truncate(describe(error)));
    }
    const problem = viewValueProblem(result);
    if (problem !== null) throw new HostError('handler_failed', `the view ${viewIdValue}: ${problem}`);
    return result as Json;
  }

  /** A file change the app saw for one of this extension's watches. */
  private async fileEvent(id: string, glob: string, path: string, kind: FileEventKind): Promise<undefined> {
    const record = this.require(id);
    if (record.state !== 'active') throw new HostError('not_active', `${id} is not active`);
    const watcher = record.watchers.get(glob);
    // A watch removed while the event was on its way is not an error.
    if (watcher === undefined) return undefined;
    try {
      await watcher({ path, kind });
    } catch (error) {
      throw new HostError('handler_failed', truncate(describe(error)));
    }
    return undefined;
  }

  private unload(id: string): void {
    this.extensions.delete(id);
    for (const [callId, call] of this.pending) {
      if (call.extensionId === id) {
        this.pending.delete(callId);
        call.reject(new ApiError('unloaded', `${id} was unloaded`));
      }
    }
  }

  private forgetRegistrations(record: ExtensionRecord): void {
    record.commands.clear();
    record.views.clear();
    record.watchers.clear();
  }

  private require(id: string): ExtensionRecord {
    const record = this.extensions.get(id);
    if (record === undefined) throw new HostError('unknown_extension', `${id} is not loaded`);
    return record;
  }

  private answer(message: Envelope): void {
    const call = this.pending.get(message.id);
    if (call === undefined) return;
    this.pending.delete(message.id);
    const payload = message.payload;
    if (payload.ok === true) {
      call.resolve(payload.value as Json | undefined);
    } else {
      const error = payload.error as { code: ErrorCode; message: string };
      call.reject(new ApiError(error.code, error.message));
    }
  }

  private reply(id: number, payload: Record<string, unknown>): void {
    this.write(encode({ v: PROTOCOL_VERSION, id, type: RESPONSE_TYPE, payload }));
  }

  private contextFor(record: ExtensionRecord): Context {
    const call = (method: ApiMethod, params: Record<string, unknown>) => this.callApi(record.id, method, params);
    const registering = (what: string) => {
      if (record.state !== 'activating') throw new Error(`${what} are registered while the extension activates`);
    };
    return {
      commands: {
        register: (id: string, handler: () => unknown) => {
          registering('commands');
          if (typeof id !== 'string' || !commandId(id)) throw new Error(`"${String(id)}" is not a command id`);
          if (typeof handler !== 'function') throw new Error('a command needs a handler function');
          if (record.commands.has(id)) throw new Error(`${id} is already registered`);
          if (record.commands.size >= MAX_COMMANDS) throw new Error(`at most ${MAX_COMMANDS} commands`);
          record.commands.set(id, handler);
        },
        execute: (id: string) => this.runCommand(record, id),
      },
      views: {
        register: (id: string, provider: () => unknown) => {
          registering('views');
          if (!viewId(id)) throw new Error(`"${String(id)}" is not a view name`);
          if (typeof provider !== 'function') throw new Error('a view needs a provider function');
          if (record.views.has(id)) throw new Error(`${id} is already registered`);
          if (record.views.size >= MAX_VIEWS) throw new Error(`at most ${MAX_VIEWS} views`);
          record.views.set(id, provider);
        },
      },
      ui: {
        notify: (message: string) => call('ui.notify', { message }),
        statusBar: (text: string) => call('ui.statusBar', { text }),
        quickPick: (title: string, items: Array<{ label: string; value: string }>) =>
          call('ui.quickPick', { title, items }),
      },
      workspace: {
        readFile: (path: string) => call('workspace.readFile', { path }),
        list: (path: string) => call('workspace.list', { path }),
        onChange: (glob: string, handler: WatchHandler) => {
          registering('watches');
          if (typeof handler !== 'function') throw new Error('a watch needs a handler function');
          if (!record.watchers.has(glob) && record.watchers.size >= MAX_WATCHES) {
            throw new Error(`at most ${MAX_WATCHES} watches`);
          }
          record.watchers.set(glob, handler);
          // If the app refuses the watch, it is not kept.
          return call('workspace.onChange', { glob }).catch((error: unknown) => {
            record.watchers.delete(glob);
            throw error;
          });
        },
      },
      editor: {
        insert: (text: string) => call('editor.insert', { text }),
        selection: () => call('editor.selection', {}),
        decorate: (ranges) => call('editor.decorate', { ranges }),
      },
      storage: {
        get: (key: string) => call('storage.get', { key }),
        set: (key: string, value: Json) => call('storage.set', { key, value }),
      },
    };
  }
}
