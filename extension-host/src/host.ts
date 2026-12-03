/**
 * The extension host (Phase 8 W5, ADR-0017): one process for every enabled
 * extension. It holds each extension's code and the commands it registered,
 * and it runs them when the app asks. Everything an extension asks of the
 * app goes out as an `api.call`; the app decides whether a grant covers it.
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
  isJson,
  type Json,
  MAX_ERROR_CHARS,
  MAX_LINE_CHARS,
  PROTOCOL_VERSION,
  RESPONSE_TYPE,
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

/** The object an extension's code is given: the v1 API and nothing else. */
export interface Context {
  readonly commands: {
    register(id: string, handler: () => unknown): void;
  };
  readonly ui: {
    notify(message: string): Promise<Json | undefined>;
    statusBar(text: string): Promise<Json | undefined>;
  };
  readonly workspace: {
    readFile(path: string): Promise<Json | undefined>;
    list(path: string): Promise<Json | undefined>;
  };
  readonly editor: {
    insert(text: string): Promise<Json | undefined>;
    selection(): Promise<Json | undefined>;
    decorate(ranges: Array<{ from: number; to: number; className: string }>): Promise<Json | undefined>;
  };
  readonly storage: {
    get(key: string): Promise<Json | undefined>;
    set(key: string, value: Json): Promise<Json | undefined>;
  };
}

type Handler = () => unknown;

type ExtensionState = 'loaded' | 'activating' | 'active';

interface ExtensionRecord {
  readonly id: string;
  readonly source: string;
  state: ExtensionState;
  readonly commands: Map<string, Handler>;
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
      case 'ext.unload':
        this.unload(payload.extensionId as string);
        return undefined;
      default:
        throw new HostError('unknown_type', `no handler for ${message.type}`);
    }
  }

  private load(id: string, source: string): undefined {
    if (this.extensions.has(id)) throw new HostError('already_loaded', `${id} is already loaded`);
    this.extensions.set(id, { id, source, state: 'loaded', commands: new Map() });
    return undefined;
  }

  /** Runs the extension's code once; its top level registers its commands. */
  private activate(id: string): Json {
    const record = this.require(id);
    if (record.state === 'active') return { commands: [...record.commands.keys()] };
    if (record.state === 'activating') throw new HostError('internal', `${id} is already activating`);
    record.state = 'activating';
    try {
      // The source is the extension's own script, evaluated with the v1 API
      // as its one parameter. Strict mode, as the package's code is written.
      const body = new Function('codeforge', `"use strict";\n${record.source}`) as (api: Context) => void;
      body(this.contextFor(record));
    } catch (error) {
      record.commands.clear();
      record.state = 'loaded';
      throw new HostError('activation_failed', truncate(describe(error)));
    }
    record.state = 'active';
    return { commands: [...record.commands.keys()] };
  }

  private async command(id: string, commandIdValue: string): Promise<Json | undefined> {
    const record = this.require(id);
    if (record.state !== 'active') throw new HostError('not_active', `${id} is not active`);
    const handler = record.commands.get(commandIdValue);
    if (handler === undefined) throw new HostError('unknown_command', `${id} has no command ${commandIdValue}`);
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

  private unload(id: string): void {
    this.extensions.delete(id);
    for (const [callId, call] of this.pending) {
      if (call.extensionId === id) {
        this.pending.delete(callId);
        call.reject(new ApiError('unloaded', `${id} was unloaded`));
      }
    }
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
    return {
      commands: {
        register: (id: string, handler: () => unknown) => {
          if (record.state !== 'activating') {
            throw new Error('commands are registered while the extension activates');
          }
          if (typeof id !== 'string' || !commandId(id)) throw new Error(`"${String(id)}" is not a command id`);
          if (typeof handler !== 'function') throw new Error('a command needs a handler function');
          if (record.commands.has(id)) throw new Error(`${id} is already registered`);
          record.commands.set(id, handler);
        },
      },
      ui: {
        notify: (message: string) => call('ui.notify', { message }),
        statusBar: (text: string) => call('ui.statusBar', { text }),
      },
      workspace: {
        readFile: (path: string) => call('workspace.readFile', { path }),
        list: (path: string) => call('workspace.list', { path }),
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
