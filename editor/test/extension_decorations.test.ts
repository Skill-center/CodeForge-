import { EditorState } from '@codemirror/state';
import { describe, expect, it } from 'vitest';

import { extensionDecorations, setOwnerDecorations, shownDecorations } from '../src/editor/extension_decorations';

const start = (text: string) => EditorState.create({ doc: text, extensions: extensionDecorations() });
const decorate = (state: EditorState, owner: string, ranges: Array<[number, number, 'highlight' | 'note' | 'warning' | 'error']>) =>
  state.update({
    effects: setOwnerDecorations.of({ owner, ranges: ranges.map(([from, to, tone]) => ({ from, to, tone })) }),
  }).state;

describe('extension decorations (Phase 8 W5)', () => {
  it('shows an owner’s ranges under their tone', () => {
    const state = decorate(start('hello world'), 'forge.a', [[0, 5, 'note']]);
    expect(shownDecorations(state).get('forge.a')).toEqual([{ from: 0, to: 5, tone: 'note' }]);
  });

  it('replaces one owner’s ranges and leaves another owner’s alone', () => {
    let state = decorate(start('hello world'), 'forge.a', [[0, 5, 'note']]);
    state = decorate(state, 'forge.b', [[6, 11, 'error']]);
    state = decorate(state, 'forge.a', [[1, 2, 'warning']]);
    const shown = shownDecorations(state);
    expect(shown.get('forge.a')).toEqual([{ from: 1, to: 2, tone: 'warning' }]);
    expect(shown.get('forge.b')).toEqual([{ from: 6, to: 11, tone: 'error' }]);
  });

  it('clears an owner with an empty list and no one else', () => {
    let state = decorate(start('hello world'), 'forge.a', [[0, 5, 'highlight']]);
    state = decorate(state, 'forge.b', [[6, 11, 'highlight']]);
    state = decorate(state, 'forge.a', []);
    const shown = shownDecorations(state);
    expect(shown.has('forge.a')).toBe(false);
    expect(shown.get('forge.b')).toEqual([{ from: 6, to: 11, tone: 'highlight' }]);
  });

  it('keeps the marks on their text through an edit', () => {
    let state = decorate(start('hello world'), 'forge.a', [[6, 11, 'note']]);
    state = state.update({ changes: { from: 0, insert: 'XX' } }).state;
    expect(shownDecorations(state).get('forge.a')).toEqual([{ from: 8, to: 13, tone: 'note' }]);
  });

  it('drops an empty range and clamps one that runs past the end', () => {
    const state = decorate(start('hello'), 'forge.a', [
      [2, 2, 'note'],
      [0, 99, 'warning'],
    ]);
    expect(shownDecorations(state).get('forge.a')).toEqual([{ from: 0, to: 5, tone: 'warning' }]);
  });
});
