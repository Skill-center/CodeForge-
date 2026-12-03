import { describe, expect, it } from 'vitest';

import { ExtensionHost } from '../src/host';
import { type Envelope, encode } from '../src/protocol';

const ID = 'forge.python-snippets';

/** A host wired to a list of the lines it writes, parsed. */
function rig() {
  const out: Envelope[] = [];
  const host = new ExtensionHost((line) => {
    out.push(JSON.parse(line) as Envelope);
  });
  let nextId = 1;
  const request = (type: string, payload: Record<string, unknown>) => {
    const id = nextId++;
    host.receive(JSON.stringify({ v: 1, id, type, payload }));
    return id;
  };
  const answer = (id: number, payload: Record<string, unknown>) => {
    host.receive(JSON.stringify({ v: 1, id, type: 'response', payload }));
  };
  const settle = () => new Promise((resolve) => setImmediate(resolve));
  /** The response to request [id], once it is written. */
  const responseTo = (id: number) => out.find((m) => m.type === 'response' && m.id === id);
  const calls = () => out.filter((m) => m.type === 'api.call');
  return { host, out, request, answer, settle, responseTo, calls };
}

describe('ExtensionHost', () => {
  it('answers a ping with the protocol version', async () => {
    const r = rig();
    const id = r.request('ext.ping', {});
    await r.settle();
    expect(r.responseTo(id)?.payload).toEqual({ ok: true, value: { protocol: 1, extensions: 0 } });
  });

  it('loads, activates and lists the commands the source registers', async () => {
    const r = rig();
    r.request('ext.load', {
      extensionId: ID,
      source: "codeforge.commands.register('py.runFile', () => 'ran');",
    });
    const activate = r.request('ext.activate', { extensionId: ID });
    await r.settle();
    expect(r.responseTo(activate)?.payload).toEqual({ ok: true, value: { commands: ['py.runFile'] } });
  });

  it('runs a command and returns its JSON value', async () => {
    const r = rig();
    r.request('ext.load', {
      extensionId: ID,
      source: "codeforge.commands.register('py.count', async () => ({ lines: 3, tags: ['a'] }));",
    });
    r.request('ext.activate', { extensionId: ID });
    const run = r.request('ext.command', { extensionId: ID, commandId: 'py.count' });
    await r.settle();
    expect(r.responseTo(run)?.payload).toEqual({ ok: true, value: { lines: 3, tags: ['a'] } });
  });

  it('answers a command that returns nothing with ok alone', async () => {
    const r = rig();
    r.request('ext.load', { extensionId: ID, source: "codeforge.commands.register('py.quiet', () => {});" });
    r.request('ext.activate', { extensionId: ID });
    const run = r.request('ext.command', { extensionId: ID, commandId: 'py.quiet' });
    await r.settle();
    expect(r.responseTo(run)?.payload).toEqual({ ok: true });
  });

  it('reports a failing command as handler_failed, and the host goes on', async () => {
    const r = rig();
    r.request('ext.load', {
      extensionId: ID,
      source: "codeforge.commands.register('py.boom', () => { throw new Error('bad input'); });",
    });
    r.request('ext.activate', { extensionId: ID });
    const boom = r.request('ext.command', { extensionId: ID, commandId: 'py.boom' });
    const ping = r.request('ext.ping', {});
    await r.settle();
    expect(r.responseTo(boom)?.payload).toEqual({ ok: false, error: { code: 'handler_failed', message: 'bad input' } });
    expect(r.responseTo(ping)?.payload).toMatchObject({ ok: true });
  });

  it('refuses a command that is not registered, or whose extension is not active', async () => {
    const r = rig();
    r.request('ext.load', { extensionId: ID, source: "codeforge.commands.register('py.a', () => 1);" });
    const early = r.request('ext.command', { extensionId: ID, commandId: 'py.a' });
    r.request('ext.activate', { extensionId: ID });
    const missing = r.request('ext.command', { extensionId: ID, commandId: 'py.b' });
    await r.settle();
    expect(r.responseTo(early)?.payload).toMatchObject({ ok: false, error: { code: 'not_active' } });
    expect(r.responseTo(missing)?.payload).toMatchObject({ ok: false, error: { code: 'unknown_command' } });
  });

  it('reports an activation that throws, and clears what it registered', async () => {
    const r = rig();
    r.request('ext.load', {
      extensionId: ID,
      source: "codeforge.commands.register('py.a', () => 1); throw new TypeError('no such thing');",
    });
    const activate = r.request('ext.activate', { extensionId: ID });
    const run = r.request('ext.command', { extensionId: ID, commandId: 'py.a' });
    await r.settle();
    expect(r.responseTo(activate)?.payload).toEqual({
      ok: false,
      error: { code: 'activation_failed', message: 'no such thing' },
    });
    expect(r.responseTo(run)?.payload).toMatchObject({ ok: false, error: { code: 'not_active' } });
  });

  it('refuses a command registered outside activation, and a duplicate', async () => {
    const r = rig();
    r.request('ext.load', {
      extensionId: ID,
      source: [
        "codeforge.commands.register('py.a', () => 1);",
        "try { codeforge.commands.register('py.a', () => 2); } catch (e) { codeforge.ui.notify(e.message); }",
      ].join('\n'),
    });
    r.request('ext.activate', { extensionId: ID });
    await r.settle();
    const notify = r.calls().find((m) => (m.payload as { method: string }).method === 'ui.notify');
    expect((notify?.payload as { params: { message: string } }).params.message).toBe('py.a is already registered');
  });

  it('sends an API call for the extension and resolves with the answer', async () => {
    const r = rig();
    r.request('ext.load', {
      extensionId: ID,
      source: [
        "codeforge.commands.register('py.read', async () => {",
        "  const file = await codeforge.workspace.readFile('lib/main.py');",
        '  return { length: file.length };',
        '});',
      ].join('\n'),
    });
    r.request('ext.activate', { extensionId: ID });
    const run = r.request('ext.command', { extensionId: ID, commandId: 'py.read' });
    await r.settle();
    const call = r.calls().at(-1);
    expect(call?.payload).toEqual({
      extensionId: ID,
      method: 'workspace.readFile',
      params: { path: 'lib/main.py' },
    });
    r.answer(call!.id, { ok: true, value: 'print(1)\n' });
    await r.settle();
    expect(r.responseTo(run)?.payload).toEqual({ ok: true, value: { length: 9 } });
  });

  it('gives the extension the refusal the app answered with', async () => {
    const r = rig();
    r.request('ext.load', {
      extensionId: ID,
      source: [
        "codeforge.commands.register('py.write', async () => {",
        "  try { await codeforge.editor.insert('x'); return 'wrote'; }",
        '  catch (e) { return e.code; }',
        '});',
      ].join('\n'),
    });
    r.request('ext.activate', { extensionId: ID });
    const run = r.request('ext.command', { extensionId: ID, commandId: 'py.write' });
    await r.settle();
    r.answer(r.calls().at(-1)!.id, { ok: false, error: { code: 'refused', message: 'editor.write is not granted' } });
    await r.settle();
    expect(r.responseTo(run)?.payload).toEqual({ ok: true, value: 'refused' });
  });

  it('refuses an API call with bad params before it leaves the host', async () => {
    const r = rig();
    r.request('ext.load', {
      extensionId: ID,
      source: [
        "codeforge.commands.register('py.decorate', async () => {",
        "  try { await codeforge.editor.decorate([{ from: 5, to: 2, className: 'x' }]); return 'sent'; }",
        '  catch (e) { return e.code; }',
        '});',
      ].join('\n'),
    });
    r.request('ext.activate', { extensionId: ID });
    const run = r.request('ext.command', { extensionId: ID, commandId: 'py.decorate' });
    await r.settle();
    expect(r.calls()).toHaveLength(0);
    expect(r.responseTo(run)?.payload).toEqual({ ok: true, value: 'bad_payload' });
  });

  it('ends an unloaded extension: its commands go, and its pending calls fail', async () => {
    const r = rig();
    r.request('ext.load', {
      extensionId: ID,
      source: [
        "codeforge.commands.register('py.wait', async () => {",
        "  try { await codeforge.storage.get('k'); return 'answered'; }",
        '  catch (e) { return e.code; }',
        '});',
      ].join('\n'),
    });
    r.request('ext.activate', { extensionId: ID });
    const run = r.request('ext.command', { extensionId: ID, commandId: 'py.wait' });
    await r.settle();
    r.request('ext.unload', { extensionId: ID });
    await r.settle();
    expect(r.responseTo(run)?.payload).toEqual({ ok: true, value: 'unloaded' });
    const again = r.request('ext.command', { extensionId: ID, commandId: 'py.wait' });
    await r.settle();
    expect(r.responseTo(again)?.payload).toMatchObject({ ok: false, error: { code: 'unknown_extension' } });
    expect(r.host.loadedCount).toBe(0);
  });

  it('refuses a second load of the same id', async () => {
    const r = rig();
    r.request('ext.load', { extensionId: ID, source: '' });
    const again = r.request('ext.load', { extensionId: ID, source: '' });
    await r.settle();
    expect(r.responseTo(again)?.payload).toMatchObject({ ok: false, error: { code: 'already_loaded' } });
  });

  it('answers a bad line with its code, under its own id when it has one', async () => {
    const r = rig();
    r.host.receive(JSON.stringify({ v: 1, id: 42, type: 'ext.spawn', payload: {} }));
    r.host.receive('not json');
    await r.settle();
    expect(r.out[0]).toMatchObject({ id: 42, type: 'response', payload: { ok: false, error: { code: 'unknown_type' } } });
    expect(r.out[1]).toMatchObject({ id: 1, type: 'response', payload: { ok: false, error: { code: 'bad_json' } } });
  });

  it('answers a response with no pending call without writing anything', async () => {
    const r = rig();
    r.host.receive(encode({ v: 1, id: 99, type: 'response', payload: { ok: true } }).trim());
    await r.settle();
    expect(r.out).toHaveLength(0);
  });
});
