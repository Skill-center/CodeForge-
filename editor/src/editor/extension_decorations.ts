/**
 * Decorations an extension asks for (Phase 8 W5, editor.decorate), drawn in
 * the document under a tone, never a colour an extension chose.
 *
 * Each mark carries its owner (an extension id). A message replaces one
 * owner's marks and leaves every other owner's alone; the marks follow the
 * text through edits, as diagnostics do, because they live in a state field.
 */
import { type EditorState, type Extension, StateEffect, StateField } from '@codemirror/state';
import { Decoration, type DecorationSet, EditorView } from '@codemirror/view';

import type { DecorationRange, DecorationTone } from '../protocol/types';

export interface OwnerDecorations {
  readonly owner: string;
  readonly ranges: readonly DecorationRange[];
}

/** Replaces [owner]'s decorations in the document; an empty list clears them. */
export const setOwnerDecorations = StateEffect.define<OwnerDecorations>();

/** A mark per tone, built once: CSS classes the theme below draws. */
const marks: Record<DecorationTone, Decoration> = {
  highlight: Decoration.mark({ class: 'cf-ext-highlight' }),
  note: Decoration.mark({ class: 'cf-ext-note' }),
  warning: Decoration.mark({ class: 'cf-ext-warning' }),
  error: Decoration.mark({ class: 'cf-ext-error' }),
};

/** A mark for [owner]'s range: the tone's class, with the owner kept in its spec. */
function markFor(owner: string, tone: DecorationTone): Decoration {
  return Decoration.mark({ class: marks[tone].spec.class as string, owner });
}

function withoutOwner(set: DecorationSet, owner: string): DecorationSet {
  return set.update({ filter: (_from, _to, decoration) => decoration.spec.owner !== owner });
}

const field = StateField.define<DecorationSet>({
  create: () => Decoration.none,
  update(value, transaction) {
    let shown = transaction.docChanged ? value.map(transaction.changes) : value;
    for (const effect of transaction.effects) {
      if (!effect.is(setOwnerDecorations)) continue;
      const { owner, ranges } = effect.value;
      const length = transaction.state.doc.length;
      const add = ranges
        .map((range) => ({ from: Math.min(range.from, length), to: Math.min(range.to, length), tone: range.tone }))
        // A mark may not be empty: an empty range draws nothing, so it is dropped.
        .filter((range) => range.to > range.from)
        .map((range) => markFor(owner, range.tone).range(range.from, range.to));
      shown = withoutOwner(shown, owner).update({ add, sort: true });
    }
    return shown;
  },
  provide: (f) => EditorView.decorations.from(f),
});

/** The extension decorations, and their look. Installed in every document. */
export function extensionDecorations(): Extension {
  return [
    field,
    EditorView.baseTheme({
      '.cf-ext-highlight': { backgroundColor: 'rgba(128, 128, 128, 0.25)' },
      '.cf-ext-note': { borderBottom: '1px dotted currentColor' },
      '.cf-ext-warning': { textDecoration: 'underline wavy', textDecorationColor: '#b26a00' },
      '.cf-ext-error': { textDecoration: 'underline wavy', textDecorationColor: '#c62828' },
    }),
  ];
}

/** The owners and marks now shown, for tests: owner → its ranges, ascending. */
export function shownDecorations(state: EditorState): Map<string, Array<{ from: number; to: number; tone: string }>> {
  const shown = new Map<string, Array<{ from: number; to: number; tone: string }>>();
  state.field(field).between(0, state.doc.length, (from, to, decoration) => {
    const owner = decoration.spec.owner as string;
    const tone = String(decoration.spec.class).replace('cf-ext-', '');
    const list = shown.get(owner) ?? [];
    list.push({ from, to, tone });
    shown.set(owner, list);
  });
  return shown;
}
