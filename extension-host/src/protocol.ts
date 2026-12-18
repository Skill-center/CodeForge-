/**
 * The extension host's wire protocol, version 1 (Phase 8 W5; ADR-0017,
 * docs/EXTENSION_API.md §6). The Dart mirror is
 * app/lib/core/extensions/extension_host_protocol.dart: a rule changed on one
 * side changes the other, with a fixture. The shared fixtures in
 * test/fixtures/protocol/ are run by both (vitest here, and Dart's test).
 *
 * Transport: one JSON object per line on the host's stdin (from the app) and
 * stdout (to the app). Stderr is for logs only.
 *
 * Envelope: {"v": 1, "id": <int 1..2^31-1>, "type": <string>, "payload": {...}}.
 * A request and its answer share an id; each side numbers its own requests.
 * The app sends `ext.*` requests; the host sends `api.call` requests, one per
 * call an extension makes into the app. Both sides answer with `response`.
 *
 * Unknown versions, types, fields and methods are refused, never ignored:
 * both sides ship in the same APK, so an unknown field is a bug.
 */

export const PROTOCOL_VERSION = 1;

/** Upper bound for one serialized line, in UTF-16 code units. */
export const MAX_LINE_CHARS = 2 * 1024 * 1024;
/** The source of one extension's main file (ext.load). */
export const MAX_SOURCE_CHARS = 1024 * 1024;
/** The serialized value of one storage entry. */
export const MAX_STORAGE_VALUE_CHARS = 64 * 1024;
/** The most decorations one editor.decorate call carries. */
export const MAX_DECORATIONS = 1000;
/** Text an editor.insert carries. */
export const MAX_INSERT_CHARS = 1024 * 1024;
/** The longest message a `response` error carries. */
export const MAX_ERROR_CHARS = 1000;
/** The items one ui.quickPick offers. */
export const MAX_QUICK_PICK_ITEMS = 50;
/** Text a quick pick, a watch glob and a view name stay under. */
export const MAX_PICK_TEXT_CHARS = 200;
export const MAX_WATCH_GLOB_CHARS = 200;
/** The tones an editor.decorate range may name: the page draws only these. */
export const DECORATION_TONES = ['highlight', 'note', 'warning', 'error'] as const;
/** A workspace path, relative to the project. */
export const MAX_PATH_CHARS = 1024;
/** The lines one view draws, and the length of each. */
export const MAX_VIEW_LINES = 200;
export const MAX_VIEW_LINE_CHARS = 300;
export const MAX_VIEW_ID_CHARS = 64;
export const VIEW_ID_PATTERN = /^[a-z][a-z0-9+#.-]*$/;
/** Per extension: the commands, views and file watches it may register. */
export const MAX_COMMANDS = 100;
export const MAX_VIEWS = 20;
export const MAX_WATCHES = 20;
/** The kinds of file change an ext.event carries. */
export const FILE_EVENT_KINDS = ['created', 'changed', 'deleted'] as const;
export type FileEventKind = (typeof FILE_EVENT_KINDS)[number];

/** Extension ids: the manifest's rule (lower-case reverse DNS, at most 64). */
export const EXTENSION_ID_PATTERN = /^[a-z][a-z0-9]*(\.[a-z0-9][a-z0-9-]*)+$/;
export const MAX_EXTENSION_ID_CHARS = 64;
/** Command ids: the manifest's rule. */
export const COMMAND_ID_PATTERN = /^[a-z][A-Za-z0-9]*(\.[A-Za-z0-9]+)+$/;
export const MAX_COMMAND_ID_CHARS = 100;

/** The app-to-host requests. */
export const APP_REQUEST_TYPES = [
  'ext.ping',
  'ext.load',
  'ext.activate',
  'ext.command',
  'ext.view',
  'ext.event',
  'ext.unload',
] as const;
/** The host-to-app requests. */
export const HOST_REQUEST_TYPES = ['api.call'] as const;
/** Answers, in either direction. */
export const RESPONSE_TYPE = 'response';

/**
 * The API an extension may call across the wire (EXTENSION_API §5, the v1
 * set; decided in ADR-0017). Anything not listed does not exist. The app
 * checks each call's grant; the host only forwards what is well formed.
 * `commands.execute` and `commands.register` / `views.register` never cross:
 * the host runs them itself. `workspace.writeFile` is not in v1.
 */
export const API_METHODS = [
  'ui.notify',
  'ui.statusBar',
  'ui.quickPick',
  'workspace.readFile',
  'workspace.list',
  'workspace.onChange',
  'editor.insert',
  'editor.selection',
  'editor.decorate',
  'storage.get',
  'storage.set',
] as const;
export type ApiMethod = (typeof API_METHODS)[number];

/** Error codes a `response` may carry. */
export const ERROR_CODES = [
  'bad_json',
  'bad_envelope',
  'unsupported_version',
  'unknown_type',
  'bad_payload',
  'too_large',
  'unknown_extension',
  'already_loaded',
  'not_active',
  'unknown_command',
  'activation_failed',
  'handler_failed',
  'refused',
  'unavailable',
  'unloaded',
  'unknown_view',
  'quota',
  'internal',
] as const;
export type ErrorCode = (typeof ERROR_CODES)[number];

export type Json = null | boolean | number | string | Json[] | { [key: string]: Json };

export interface Envelope {
  readonly v: typeof PROTOCOL_VERSION;
  readonly id: number;
  readonly type: string;
  readonly payload: Record<string, unknown>;
}

export type Side = 'app' | 'host';

export type CheckResult = { ok: true; message: Envelope } | { ok: false; code: ErrorCode; message: string };

const MAX_ID = 2 ** 31 - 1;

function isObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function fail(code: ErrorCode, message: string): CheckResult {
  return { ok: false, code, message };
}

/** Whether [value] is JSON, as JSON.parse would make it (no undefined, no NaN). */
export function isJson(value: unknown, depth = 0): value is Json {
  if (depth > 64) return false;
  if (value === null || typeof value === 'string' || typeof value === 'boolean') return true;
  if (typeof value === 'number') return Number.isFinite(value);
  if (Array.isArray(value)) return value.every((item) => isJson(item, depth + 1));
  if (isObject(value)) return Object.values(value).every((item) => isJson(item, depth + 1));
  return false;
}

function exactKeys(value: Record<string, unknown>, keys: readonly string[]): string | null {
  for (const key of Object.keys(value)) {
    if (!keys.includes(key)) return `unknown field "${key}"`;
  }
  for (const key of keys) {
    if (!(key in value)) return `missing field "${key}"`;
  }
  return null;
}

function text(value: unknown, max: number): value is string {
  return typeof value === 'string' && value.length <= max;
}

function integer(value: unknown, min: number, max: number): value is number {
  return typeof value === 'number' && Number.isInteger(value) && value >= min && value <= max;
}

/**
 * Checks one line's JSON value against the protocol, for a message sent by
 * [from]. Every rule here is mirrored in extension_host_protocol.dart.
 */
export function checkMessage(raw: unknown, from: Side): CheckResult {
  if (!isObject(raw)) return fail('bad_envelope', 'a message is an object');
  const extra = exactKeys(raw, ['v', 'id', 'type', 'payload']);
  if (extra !== null) return fail('bad_envelope', extra);
  if (raw.v !== PROTOCOL_VERSION) return fail('unsupported_version', `version ${String(raw.v)} is not ${PROTOCOL_VERSION}`);
  if (!integer(raw.id, 1, MAX_ID)) return fail('bad_envelope', 'id is an integer from 1');
  if (typeof raw.type !== 'string') return fail('bad_envelope', 'type is a string');
  if (!isObject(raw.payload)) return fail('bad_envelope', 'payload is an object');
  const envelope = raw as unknown as Envelope;
  const payload = raw.payload;

  if (raw.type === RESPONSE_TYPE) return checkResponse(envelope, payload);

  const allowed: readonly string[] = from === 'app' ? APP_REQUEST_TYPES : HOST_REQUEST_TYPES;
  if (!allowed.includes(raw.type)) return fail('unknown_type', `"${raw.type}" is not a ${from === 'app' ? 'app' : 'host'} request`);

  const problem = from === 'app' ? checkAppRequest(raw.type, payload) : checkApiCall(payload);
  return problem === null ? { ok: true, message: envelope } : fail('bad_payload', problem);
}

function checkResponse(envelope: Envelope, payload: Record<string, unknown>): CheckResult {
  if (payload.ok === true) {
    for (const key of Object.keys(payload)) {
      if (key !== 'ok' && key !== 'value') return fail('bad_payload', `unknown field "${key}"`);
    }
    if ('value' in payload && !isJson(payload.value)) return fail('bad_payload', 'value is not JSON');
    return { ok: true, message: envelope };
  }
  if (payload.ok === false) {
    const extra = exactKeys(payload, ['ok', 'error']);
    if (extra !== null) return fail('bad_payload', extra);
    const error = payload.error;
    if (!isObject(error)) return fail('bad_payload', 'error is an object');
    const shape = exactKeys(error, ['code', 'message']);
    if (shape !== null) return fail('bad_payload', shape);
    if (typeof error.code !== 'string' || !(ERROR_CODES as readonly string[]).includes(error.code)) {
      return fail('bad_payload', 'error.code is not a protocol code');
    }
    if (!text(error.message, MAX_ERROR_CHARS)) return fail('bad_payload', 'error.message is text up to 1000 characters');
    return { ok: true, message: envelope };
  }
  return fail('bad_payload', 'ok is true or false');
}

function checkAppRequest(type: string, payload: Record<string, unknown>): string | null {
  switch (type) {
    case 'ext.ping':
      return exactKeys(payload, []);
    case 'ext.load': {
      const shape = exactKeys(payload, ['extensionId', 'source']);
      if (shape !== null) return shape;
      if (!extensionId(payload.extensionId)) return 'extensionId is not an extension id';
      if (!text(payload.source, MAX_SOURCE_CHARS)) return 'source is text up to 1 MiB';
      return null;
    }
    case 'ext.activate':
    case 'ext.unload': {
      const shape = exactKeys(payload, ['extensionId']);
      if (shape !== null) return shape;
      return extensionId(payload.extensionId) ? null : 'extensionId is not an extension id';
    }
    case 'ext.command': {
      const shape = exactKeys(payload, ['extensionId', 'commandId']);
      if (shape !== null) return shape;
      if (!extensionId(payload.extensionId)) return 'extensionId is not an extension id';
      if (!commandId(payload.commandId)) return 'commandId is not a command id';
      return null;
    }
    case 'ext.view': {
      const shape = exactKeys(payload, ['extensionId', 'viewId']);
      if (shape !== null) return shape;
      if (!extensionId(payload.extensionId)) return 'extensionId is not an extension id';
      return viewId(payload.viewId) ? null : 'viewId is not a view name';
    }
    case 'ext.event': {
      const shape = exactKeys(payload, ['extensionId', 'glob', 'path', 'kind']);
      if (shape !== null) return shape;
      if (!extensionId(payload.extensionId)) return 'extensionId is not an extension id';
      if (!text(payload.glob, MAX_WATCH_GLOB_CHARS) || payload.glob.length === 0) {
        return 'glob is text from 1 to 200 characters';
      }
      if (!text(payload.path, MAX_PATH_CHARS)) return 'path is text up to 1024 characters';
      const kind = payload.kind;
      return typeof kind === 'string' && (FILE_EVENT_KINDS as readonly string[]).includes(kind)
        ? null
        : 'kind is created, changed or deleted';
    }
    default:
      return `no check for ${type}`;
  }
}

/** The payload of an api.call, checked per method. */
export function checkApiCall(payload: Record<string, unknown>): string | null {
  const shape = exactKeys(payload, ['extensionId', 'method', 'params']);
  if (shape !== null) return shape;
  if (!extensionId(payload.extensionId)) return 'extensionId is not an extension id';
  if (typeof payload.method !== 'string' || !(API_METHODS as readonly string[]).includes(payload.method)) {
    return `method "${String(payload.method)}" is not in the API`;
  }
  if (!isObject(payload.params)) return 'params is an object';
  return checkParams(payload.method as ApiMethod, payload.params);
}

/** The params of one API method (EXTENSION_API §5). */
export function checkParams(method: ApiMethod, params: Record<string, unknown>): string | null {
  switch (method) {
    case 'ui.notify': {
      const shape = exactKeys(params, ['message']);
      if (shape !== null) return shape;
      return text(params.message, MAX_ERROR_CHARS) ? null : 'message is text up to 1000 characters';
    }
    case 'ui.statusBar': {
      const shape = exactKeys(params, ['text']);
      if (shape !== null) return shape;
      return text(params.text, 200) ? null : 'text is text up to 200 characters';
    }
    case 'ui.quickPick': {
      const shape = exactKeys(params, ['title', 'items']);
      if (shape !== null) return shape;
      if (!text(params.title, MAX_PICK_TEXT_CHARS)) return 'title is text up to 200 characters';
      if (!Array.isArray(params.items) || params.items.length === 0 || params.items.length > MAX_QUICK_PICK_ITEMS) {
        return `items is a list of 1 to ${MAX_QUICK_PICK_ITEMS}`;
      }
      for (const item of params.items) {
        if (!isObject(item)) return 'an item is an object';
        const itemShape = exactKeys(item, ['label', 'value']);
        if (itemShape !== null) return itemShape;
        if (!text(item.label, MAX_PICK_TEXT_CHARS) || item.label.length === 0) {
          return 'label is text from 1 to 200 characters';
        }
        if (!text(item.value, MAX_PICK_TEXT_CHARS) || item.value.length === 0) {
          return 'value is text from 1 to 200 characters';
        }
      }
      return null;
    }
    case 'workspace.readFile':
    case 'workspace.list': {
      const shape = exactKeys(params, ['path']);
      if (shape !== null) return shape;
      return text(params.path, MAX_PATH_CHARS) ? null : 'path is text up to 1024 characters';
    }
    case 'workspace.onChange': {
      const shape = exactKeys(params, ['glob']);
      if (shape !== null) return shape;
      return text(params.glob, MAX_WATCH_GLOB_CHARS) && params.glob.length > 0
        ? null
        : 'glob is text from 1 to 200 characters';
    }
    case 'editor.insert': {
      const shape = exactKeys(params, ['text']);
      if (shape !== null) return shape;
      return text(params.text, MAX_INSERT_CHARS) ? null : 'text is text up to 1 MiB';
    }
    case 'editor.selection':
      return exactKeys(params, []);
    case 'editor.decorate': {
      const shape = exactKeys(params, ['ranges']);
      if (shape !== null) return shape;
      if (!Array.isArray(params.ranges) || params.ranges.length > MAX_DECORATIONS) {
        return `ranges is a list of up to ${MAX_DECORATIONS}`;
      }
      for (const range of params.ranges) {
        if (!isObject(range)) return 'a range is an object';
        const rangeShape = exactKeys(range, ['from', 'to', 'tone']);
        if (rangeShape !== null) return rangeShape;
        if (!integer(range.from, 0, Number.MAX_SAFE_INTEGER)) return 'from is a position';
        if (!integer(range.to, 0, Number.MAX_SAFE_INTEGER) || range.to < range.from) return 'to is a position from from on';
        if (typeof range.tone !== 'string' || !(DECORATION_TONES as readonly string[]).includes(range.tone)) {
          return 'tone is highlight, note, warning or error';
        }
      }
      return null;
    }
    case 'storage.get': {
      const shape = exactKeys(params, ['key']);
      if (shape !== null) return shape;
      return text(params.key, 128) && params.key.length > 0 ? null : 'key is text from 1 to 128 characters';
    }
    case 'storage.set': {
      const shape = exactKeys(params, ['key', 'value']);
      if (shape !== null) return shape;
      if (!text(params.key, 128) || params.key.length === 0) return 'key is text from 1 to 128 characters';
      if (!isJson(params.value)) return 'value is not JSON';
      if (JSON.stringify(params.value).length > MAX_STORAGE_VALUE_CHARS) return 'value is larger than 64 KiB';
      return null;
    }
  }
}

export function extensionId(value: unknown): value is string {
  return typeof value === 'string' && value.length <= MAX_EXTENSION_ID_CHARS && EXTENSION_ID_PATTERN.test(value);
}

export function commandId(value: unknown): value is string {
  return typeof value === 'string' && value.length <= MAX_COMMAND_ID_CHARS && COMMAND_ID_PATTERN.test(value);
}

export function viewId(value: unknown): value is string {
  return typeof value === 'string' && value.length <= MAX_VIEW_ID_CHARS && VIEW_ID_PATTERN.test(value);
}

/**
 * The value an ext.view answers with: `{lines}`, the text the app draws in
 * the view. Null when it is well formed; the host checks it before it sends
 * it, and the app checks it again.
 */
export function viewValueProblem(value: unknown): string | null {
  if (!isObject(value)) return 'a view is an object';
  const shape = exactKeys(value, ['lines']);
  if (shape !== null) return shape;
  if (!Array.isArray(value.lines) || value.lines.length > MAX_VIEW_LINES) {
    return `lines is a list of up to ${MAX_VIEW_LINES}`;
  }
  for (const line of value.lines) {
    if (!text(line, MAX_VIEW_LINE_CHARS)) return `a line is text up to ${MAX_VIEW_LINE_CHARS} characters`;
  }
  return null;
}

/** Parses one line, then checks it. A line that is not JSON is `bad_json`. */
export function checkLine(line: string, from: Side): CheckResult {
  if (line.length > MAX_LINE_CHARS) return fail('too_large', 'a message is larger than 2 MiB');
  let raw: unknown;
  try {
    raw = JSON.parse(line);
  } catch {
    return fail('bad_json', 'the line is not JSON');
  }
  return checkMessage(raw, from);
}

/** One envelope as a line: JSON with no raw line break in it. */
export function encode(envelope: Envelope): string {
  return `${JSON.stringify(envelope)}\n`;
}
