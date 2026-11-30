/**
 * What an extension adds to the editor (Phase 8 W3): snippets under a
 * server's answers, the keys the host gave them, and a language compiled
 * in the page from word lists.
 *
 * The point these tests keep hold of is that nothing from an extension
 * runs: a language is data the page turns into a `StreamLanguage`, and a
 * snippet is a template, not code.
 */
import { type Completion, currentCompletions, startCompletion } from '@codemirror/autocomplete';
import { language as languageFacet, StringStream } from '@codemirror/language';
import { EditorSelection } from '@codemirror/state';
import { type EditorView, runScopeHandlers } from '@codemirror/view';
import { describe, expect, it, vi } from 'vitest';

import { languageParser, snippetOption, snippetTemplate } from '../src/editor/contributions';
import { EditorController } from '../src/editor/controller';
import type {
  ContributedLanguage,
  ContributionsPayload,
  EditorMessageType,
  EditorToHost,
  PageRequests,
  PageRequestType,
  PageResults,
} from '../src/protocol/types';
import { type PageRequester, type PendingRequest, RequestError } from '../src/editor/requests';
import { FakeScheduler } from './helpers';

// ------------------------------------------------------------------ kit

interface Asked {
  type: PageRequestType;
  resolve: (result: unknown) => void;
  reject: (error: RequestError) => void;
}

/** Enough of the host to answer, or refuse, the page's one request here. */
class FakeRequester implements PageRequester {
  readonly asked: Asked[] = [];
  private seq = 0;

  request<K extends PageRequestType>(type: K, _payload: PageRequests[K]): PendingRequest<PageResults[K]> {
    this.seq += 1;
    let resolve: (result: unknown) => void = () => {};
    let reject: (error: RequestError) => void = () => {};
    const result = new Promise<PageResults[K]>((res, rej) => {
      resolve = res as (result: unknown) => void;
      reject = rej;
    });
    this.asked.push({ type, resolve, reject });
    return { id: `r${this.seq}`, result };
  }

  cancel(): void {}

  last(): Asked {
    const found = this.asked.at(-1);
    if (found === undefined) throw new Error('nothing was asked');
    return found;
  }
}

interface Sent {
  type: EditorMessageType;
  payload: unknown;
}

function setup() {
  document.body.innerHTML = '<div id="editor"></div>';
  const parent = document.getElementById('editor') as HTMLElement;
  const requests = new FakeRequester();
  const sent: Sent[] = [];
  const ctl = new EditorController({
    parent,
    scheduler: new FakeScheduler(),
    requests,
    emit: (type, payload) => void sent.push({ type, payload }),
  });
  const of = <K extends EditorMessageType>(type: K): Array<EditorToHost[K]> =>
    sent.filter((m) => m.type === type).map((m) => m.payload as EditorToHost[K]);
  return { ctl, requests, sent, of, view: ctl.view };
}

async function completions(view: EditorView): Promise<readonly Completion[]> {
  await vi.waitFor(() => expect(currentCompletions(view.state).length).toBeGreaterThan(0), { timeout: 2000 });
  return currentCompletions(view.state);
}

function contributions(partial: Partial<ContributionsPayload> = {}): ContributionsPayload {
  return { snippets: [], keymap: [], languages: [], ...partial };
}

/** A small language with the shapes a real one has: comments, strings, blocks. */
const TOML: ContributedLanguage = {
  key: 'acme.toml/toml',
  label: 'TOML',
  spec: {
    name: 'toml',
    lineComment: '#',
    keywords: ['true', 'false'],
    types: ['datetime'],
    constants: ['inf', 'nan'],
    operators: ['=', '.'],
    strings: [{ start: '"', end: '"', escape: '\\' }],
    brackets: ['[]', '{}'],
    indent: { unit: 2, increase: ['['], decrease: [']'] },
  },
};

const snippets = (language: string, prefix: string, body: string, label = prefix) => ({
  language,
  items: [{ prefix, label, body }],
});

// --------------------------------------------------------------- snippets

describe('snippet templates', () => {
  it('keeps a field, and leaves an escaped dollar as a plain one', () => {
    expect(snippetTemplate('print(${value})')).toBe('print(${value})');
    expect(snippetTemplate('cost is \\$5')).toBe('cost is $5');
    // An escaped dollar in front of a brace must not become a field.
    expect(snippetTemplate('\\${HOME}')).toBe('$\\{HOME}');
  });

  it('sorts under its own heading, below anything a server answers', () => {
    const option = snippetOption({ prefix: 'def', label: 'function', body: 'def ${name}():' });
    expect(option).toMatchObject({ label: 'def', detail: 'function', boost: -99 });
    expect(option.section).toMatchObject({ name: 'Snippets' });
    expect(typeof option.apply).toBe('function');
  });
});

describe('contributed snippets', () => {
  it('lists a snippet after the server items, and inserts it with its fields', async () => {
    const { ctl, requests, view } = setup();
    ctl.handle('editor.contributions', contributions({ snippets: [snippets('python', 'def', 'def ${name}():\n    ${body}')] }));
    ctl.handle('doc.open', { docId: 'd1', text: 'de', language: 'python', version: 0 });
    view.dispatch({ selection: { anchor: 2 } });
    startCompletion(view);
    await vi.waitFor(() => expect(requests.asked.length).toBe(1));
    requests.last().resolve({ resultId: 'c1', incomplete: false, items: [{ label: 'default_timer' }] });
    const options = await completions(view);
    expect(options.map((o) => o.label)).toEqual(['default_timer', 'def']);

    const snippet = options.find((o) => o.label === 'def');
    (snippet?.apply as (v: EditorView, c: Completion, from: number, to: number) => void)(view, snippet!, 0, 2);
    expect(view.state.doc.toString()).toBe('def name():\n    body');
    // The cursor sits on the first field, ready to be typed over.
    expect(view.state.selection.main).toMatchObject({ from: 4, to: 8 });
  });

  it('answers on its own for a language no server analyses', async () => {
    const { ctl, requests, view } = setup();
    ctl.handle('editor.contributions', contributions({ snippets: [snippets('plaintext', 'sig', 'Kind regards,\n${name}')] }));
    ctl.handle('doc.open', { docId: 'd1', text: 'si', language: 'plaintext', version: 0 });
    view.dispatch({ selection: { anchor: 2 } });
    startCompletion(view);
    const options = await completions(view);
    expect(options.map((o) => o.label)).toEqual(['sig']);
    expect(requests.asked).toHaveLength(0);
  });

  it('gives each language only its own snippets, and forgets them all when the list empties', async () => {
    const { ctl, view } = setup();
    ctl.handle(
      'editor.contributions',
      contributions({ snippets: [snippets('plaintext', 'sig', 'Kind regards'), snippets('python', 'cls', 'class ${N}:')] }),
    );
    ctl.handle('doc.open', { docId: 'd1', text: '', language: 'plaintext', version: 0 });
    startCompletion(view);
    expect((await completions(view)).map((o) => o.label)).toEqual(['sig']);

    // The extension is switched off: the page is told everything again,
    // and the list it was serving has to go with it.
    ctl.handle('editor.contributions', contributions());
    startCompletion(view);
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(currentCompletions(view.state)).toHaveLength(0);
  });
});

// ----------------------------------------------------------------- keymap

describe('contributed keymap', () => {
  const press = (view: EditorView, key: string, mods: Partial<KeyboardEventInit> = {}) =>
    runScopeHandlers(view, new KeyboardEvent('keydown', { key, ...mods }), 'editor');

  it('runs an editor command, and an app shortcut the host hears about', () => {
    const { ctl, view, sent, of } = setup();
    ctl.handle('doc.open', { docId: 'd1', text: 'a\nb', language: 'plaintext', version: 0 });
    ctl.handle('editor.contributions', contributions({
      keymap: [
        { key: 'Alt-7', command: 'toggleComment' },
        { key: 'Alt-9', command: 'palette' },
      ],
    }));
    expect(press(view, '7', { altKey: true })).toBe(true);
    expect(view.state.doc.toString()).toBe('a\nb');
    expect(press(view, '9', { altKey: true })).toBe(true);
    expect(of('app.shortcut').at(-1)).toEqual({ shortcut: 'palette' });
    expect(sent.filter((m) => m.type === 'app.shortcut')).toHaveLength(1);
  });

  it('wins over the key the page binds itself, and gives it back when it goes', () => {
    const { ctl, view, of } = setup();
    ctl.handle('doc.open', { docId: 'd1', text: '', language: 'plaintext', version: 0 });
    ctl.handle('editor.contributions', contributions({ keymap: [{ key: 'Mod-s', command: 'palette' }] }));
    expect(press(view, 's', { ctrlKey: true })).toBe(true);
    expect(of('app.shortcut').at(-1)).toEqual({ shortcut: 'palette' });

    ctl.handle('editor.contributions', contributions());
    expect(press(view, 's', { ctrlKey: true })).toBe(true);
    expect(of('app.shortcut').at(-1)).toEqual({ shortcut: 'save' });
  });

  it('works in a document opened before the keys arrived and in one opened after', () => {
    const { ctl, view, of } = setup();
    ctl.handle('doc.open', { docId: 'before', text: '', language: 'plaintext', version: 0 });
    ctl.handle('editor.contributions', contributions({ keymap: [{ key: 'Alt-9', command: 'palette' }] }));
    ctl.handle('doc.open', { docId: 'after', text: '', language: 'plaintext', version: 0, activate: true });
    expect(press(view, '9', { altKey: true })).toBe(true);
    ctl.handle('doc.activate', { docId: 'before' });
    expect(press(view, '9', { altKey: true })).toBe(true);
    expect(of('app.shortcut')).toHaveLength(2);
  });
});

// --------------------------------------------------------------- language

describe('contributed language', () => {
  /** The roles the parser gives each token of [text], in order. */
  function roles(text: string): Array<[string, string]> {
    const parser = languageParser(TOML.spec);
    const state = parser.startState?.(2) ?? ({} as never);
    const found: Array<[string, string]> = [];
    for (const line of text.split('\n')) {
      const stream = new StringStream(line, 2, 2);
      while (!stream.eol()) {
        stream.start = stream.pos;
        const role = parser.token(stream, state);
        // A parser that stops moving hangs the editor: say so here instead.
        if (stream.pos === stream.start) throw new Error('the parser did not move');
        if (role !== null) found.push([role, stream.current()]);
      }
    }
    return found;
  }

  it('colours keywords, strings, comments, numbers and brackets', () => {
    expect(roles('[server]')).toEqual([
      ['cfBracket', '['],
      ['cfName', 'server'],
      ['cfBracket', ']'],
    ]);
    expect(roles('port = 8080 # the port')).toEqual([
      ['cfName', 'port'],
      ['cfOperator', '='],
      ['cfNumber', '8080'],
      ['cfComment', '# the port'],
    ]);
    expect(roles('tls = true')).toEqual([
      ['cfName', 'tls'],
      ['cfOperator', '='],
      ['cfKeyword', 'true'],
    ]);
    expect(roles('name = "a \\" b"')).toEqual([
      ['cfName', 'name'],
      ['cfOperator', '='],
      ['cfString', '"a \\" b"'],
    ]);
  });

  it('gives up an unterminated string at the end of its line', () => {
    // Otherwise one stray quote would colour the rest of the file.
    expect(roles('a = "oops\nb = 1')).toEqual([
      ['cfName', 'a'],
      ['cfOperator', '='],
      ['cfString', '"oops'],
      ['cfName', 'b'],
      ['cfOperator', '='],
      ['cfNumber', '1'],
    ]);
  });

  it('never stalls on a character the language says nothing about', () => {
    expect(() => roles('¤ ≈ \t§')).not.toThrow();
  });

  it('colours a document the host opened under it, and goes back to plain text when it goes', () => {
    const { ctl, view } = setup();
    ctl.handle('editor.contributions', contributions({ languages: [TOML] }));
    ctl.handle('doc.open', {
      docId: 'd1',
      text: '[server]\nport = 8080\n',
      language: 'plaintext',
      contributedLanguage: 'acme.toml/toml',
      version: 0,
    });
    expect(view.state.facet(languageFacet)?.name).toBe('toml');

    ctl.handle('editor.contributions', contributions());
    expect(view.state.facet(languageFacet)?.name).not.toBe('toml');
  });

  it('indents inside a block the language opened', () => {
    const { ctl, view } = setup();
    ctl.handle('editor.contributions', contributions({ languages: [TOML] }));
    ctl.handle('doc.open', {
      docId: 'd1',
      text: '{\n',
      language: 'plaintext',
      contributedLanguage: 'acme.toml/toml',
      version: 0,
    });
    view.dispatch({ selection: EditorSelection.cursor(view.state.doc.length) });
    expect(ctl.exec('insertIndent')).toBe(true);
    expect(view.state.doc.toString()).toBe('{\n  ');
  });

  it('ignores a key it does not know, leaving the document in its own language', () => {
    const { ctl, view } = setup();
    ctl.handle('doc.open', {
      docId: 'd1',
      text: 'x = 1',
      language: 'plaintext',
      contributedLanguage: 'gone.ext/thing',
      version: 0,
    });
    expect(() => ctl.handle('doc.snapshot', { docId: 'd1' })).not.toThrow();
    expect(view.state.doc.toString()).toBe('x = 1');
  });

  it('switches a document onto a contributed language and back (Save As)', () => {
    const { ctl, view } = setup();
    ctl.handle('editor.contributions', contributions({ languages: [TOML] }));
    ctl.handle('doc.open', { docId: 'd1', text: 'a = 1', language: 'plaintext', version: 0 });
    ctl.handle('doc.setLanguage', { docId: 'd1', language: 'plaintext', contributedLanguage: 'acme.toml/toml' });
    expect(view.state.facet(languageFacet)?.name).toBe('toml');
    ctl.handle('doc.setLanguage', { docId: 'd1', language: 'json' });
    expect(view.state.facet(languageFacet)?.name).toBe('json');
  });

  it('serves the snippets its own name carries to a document in it', async () => {
    const { ctl, view } = setup();
    ctl.handle('editor.contributions', contributions({ languages: [TOML], snippets: [snippets('toml', 'tbl', '[${name}]')] }));
    ctl.handle('doc.open', {
      docId: 'd1',
      text: 'tb',
      language: 'plaintext',
      contributedLanguage: 'acme.toml/toml',
      version: 0,
    });
    view.dispatch({ selection: { anchor: 2 } });
    startCompletion(view);
    expect((await completions(view)).map((o) => o.label)).toEqual(['tbl']);
  });
});
