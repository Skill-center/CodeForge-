/**
 * What an extension adds to the editor (Phase 8 W3; docs/EXTENSION_API.md
 * §4.1): snippets, a keymap and a language, compiled here in the page.
 *
 * No code from an extension runs for any of this. The host sends data it
 * has already read and checked (`Tier0Content.kt`), and this module turns
 * that data into CodeMirror extensions:
 *
 *  * **Snippets** become completions in a section of their own. A section
 *    sorts below the unsectioned options, and the boost puts them at the
 *    bottom besides, so a snippet never pushes a language server's answer
 *    down the list.
 *  * **A language** becomes a `StreamLanguage` built from literal word
 *    lists. There is no grammar to run and no pattern to compile: a list
 *    of keywords, a few string and comment delimiters, and brackets.
 *  * **A keymap** becomes `KeyBinding`s over the commands the page
 *    already has. The host decided who gets which key before sending
 *    them (`extension_keymap.dart`), so there is nothing to resolve here.
 */
import { type Completion, type CompletionSource, snippetCompletion } from '@codemirror/autocomplete';
import { indentUnit, LanguageSupport, StreamLanguage, type StreamParser } from '@codemirror/language';
import type { Extension } from '@codemirror/state';
import { tags as t } from '@lezer/highlight';

import type { ContributedLanguage, ContributedLanguageSpec, ContributedSnippet } from '../protocol/types';

/**
 * The tokens a contributed language can emit, named so they cannot
 * collide with a built-in parser's, and mapped onto exactly the seven
 * syntax roles the palette audits (theme.ts). Identifiers and brackets
 * are tagged but uncoloured: the eye needs them plain.
 */
const TOKEN_TABLE = {
  cfKeyword: t.keyword,
  cfType: t.typeName,
  cfConstant: t.atom,
  cfString: t.string,
  cfComment: t.comment,
  cfNumber: t.number,
  cfOperator: t.operator,
  cfBracket: t.bracket,
  cfName: t.variableName,
};

/** Where snippets sit in the completion list: last, under their own head. */
const SNIPPET_SECTION = { name: 'Snippets', rank: 99 };

/** Below every answer a language server can give (lsp.ts boosts to -99). */
const SNIPPET_BOOST = -99;

/** What a word of a contributed language may be made of. */
const WORD = /[A-Za-z_$\u00a1-\uffff][\w$\u00a1-\uffff]*/y;

/**
 * The body as CodeMirror's snippet template.
 *
 * The two syntaxes are nearly the same — `${name}` is a field in both —
 * except for the dollar an author escaped. CodeMirror has no `\$`, so an
 * escaped dollar before a brace is written as `$\{`, which it unescapes
 * back to `${` without reading a field.
 */
export function snippetTemplate(body: string): string {
  let out = '';
  for (let i = 0; i < body.length; i++) {
    if (body[i] === '\\' && body[i + 1] === '$') {
      if (body[i + 2] === '{') {
        out += '$\\{';
        i += 2;
      } else {
        out += '$';
        i += 1;
      }
      continue;
    }
    out += body[i];
  }
  return out;
}

/** One contributed snippet as a completion. */
export function snippetOption(snippet: ContributedSnippet): Completion {
  const completion: Completion = {
    label: snippet.prefix,
    detail: snippet.label,
    type: 'text',
    boost: SNIPPET_BOOST,
    section: SNIPPET_SECTION,
  };
  if (snippet.description !== undefined && snippet.description !== '') {
    const text = snippet.description;
    completion.info = () => {
      const box = document.createElement('div');
      box.className = 'cm-cf-info';
      box.textContent = text;
      return box;
    };
  }
  return snippetCompletion(snippetTemplate(snippet.body), completion);
}

/**
 * The completion source for [snippets], or null when there are none.
 *
 * It answers from the word before the cursor, like the word fallback, and
 * stays valid while that word grows so the list filters without another
 * round.
 */
export function snippetSource(snippets: readonly ContributedSnippet[]): CompletionSource | null {
  if (snippets.length === 0) return null;
  const options = snippets.map(snippetOption);
  return (context) => {
    const before = context.matchBefore(/[\w$+.-]+/);
    if (before === null) return context.explicit ? { from: context.pos, options } : null;
    return { from: before.from, options, validFor: /^[\w$+.-]*$/ };
  };
}

interface LanguageState {
  /** The string rule being read, when one runs past the end of a line. */
  string: number;
  /** Inside a block comment. */
  comment: boolean;
  /** Open `increase` tokens, for indentation. */
  depth: number;
}

function words(list: readonly string[] | undefined, fold: boolean): Set<string> {
  const set = new Set<string>();
  for (const word of list ?? []) set.add(fold ? word.toLowerCase() : word);
  return set;
}

/** Longest first, so `===` is read before `==`. */
function byLength(list: readonly string[] | undefined): string[] {
  return [...(list ?? [])].sort((a, b) => b.length - a.length);
}

/**
 * A `StreamParser` for [spec]: one pass over each line, matching literal
 * delimiters and whole words. Nothing here is built from a pattern the
 * extension wrote — the only regular expressions are this file's own.
 */
export function languageParser(spec: ContributedLanguageSpec): StreamParser<LanguageState> {
  const fold = spec.caseInsensitive === true;
  const keywords = words(spec.keywords, fold);
  const types = words(spec.types, fold);
  const constants = words(spec.constants, fold);
  const operators = byLength(spec.operators);
  const strings = spec.strings ?? [];
  const brackets = spec.brackets ?? [];
  const open = new Set(brackets.map((pair) => pair[0]));
  const close = new Set(brackets.map((pair) => pair[1]));
  const line = spec.lineComment;
  // Both halves or neither: a host that sent one is not worth a crash
  // inside the tokenizer, where it would take the whole page down.
  const pair = spec.blockComment;
  const block =
    pair !== undefined && typeof pair[0] === 'string' && pair[0] !== '' && typeof pair[1] === 'string' && pair[1] !== ''
      ? pair
      : undefined;
  const numbers = spec.numbers !== false;
  const names = spec.identifiers !== false;
  const increase = byLength(spec.indent?.increase);
  const decrease = byLength(spec.indent?.decrease);
  const unit = spec.indent?.unit ?? 2;

  /** Reads to the end of the string rule [index], or to the line's end. */
  const readString = (stream: Parameters<StreamParser<LanguageState>['token']>[0], index: number, state: LanguageState): string => {
    const rule = strings[index];
    if (rule === undefined) {
      stream.skipToEnd();
      state.string = -1;
      return 'cfString';
    }
    while (!stream.eol()) {
      if (rule.escape !== undefined && rule.escape !== '' && stream.match(rule.escape)) {
        // The escape takes whatever follows it, including the end.
        stream.next();
        continue;
      }
      if (stream.match(rule.end)) {
        state.string = -1;
        return 'cfString';
      }
      stream.next();
    }
    // Unterminated: a multiline rule carries on, anything else gives up at
    // the line's end, so one stray quote cannot colour the whole file.
    state.string = rule.multiline === true ? index : -1;
    return 'cfString';
  };

  return {
    name: spec.name,
    startState: () => ({ string: -1, comment: false, depth: 0 }),
    copyState: (state) => ({ ...state }),
    token(stream, state) {
      if (state.comment && block !== undefined) {
        while (!stream.eol()) {
          if (stream.match(block[1])) {
            state.comment = false;
            return 'cfComment';
          }
          stream.next();
        }
        return 'cfComment';
      }
      if (state.string >= 0) return readString(stream, state.string, state);
      if (stream.eatSpace()) return null;

      if (line !== undefined && line !== '' && stream.match(line)) {
        stream.skipToEnd();
        return 'cfComment';
      }
      if (block !== undefined && stream.match(block[0])) {
        state.comment = true;
        while (!stream.eol()) {
          if (stream.match(block[1])) {
            state.comment = false;
            break;
          }
          stream.next();
        }
        return 'cfComment';
      }
      for (let i = 0; i < strings.length; i++) {
        const rule = strings[i];
        if (rule !== undefined && stream.match(rule.start)) return readString(stream, i, state);
      }

      const ch = stream.peek() ?? '';
      if (numbers && /[0-9]/.test(ch)) {
        stream.eatWhile(/[0-9a-fA-FxXoObB_.]/);
        return 'cfNumber';
      }

      WORD.lastIndex = stream.pos;
      const word = WORD.exec(stream.string);
      if (word !== null && word.index === stream.pos) {
        stream.pos += word[0].length;
        const text = fold ? word[0].toLowerCase() : word[0];
        if (keywords.has(text)) {
          if (increase.includes(word[0])) state.depth += 1;
          if (decrease.includes(word[0])) state.depth = Math.max(0, state.depth - 1);
          return 'cfKeyword';
        }
        if (types.has(text)) return 'cfType';
        if (constants.has(text)) return 'cfConstant';
        return names ? 'cfName' : null;
      }

      if (open.has(ch) || close.has(ch)) {
        stream.next();
        if (increase.includes(ch)) state.depth += 1;
        if (decrease.includes(ch)) state.depth = Math.max(0, state.depth - 1);
        return 'cfBracket';
      }
      for (const operator of operators) {
        if (operator !== '' && stream.match(operator)) return 'cfOperator';
      }
      // Something this language says nothing about: one character, plain.
      stream.next();
      return null;
    },
    indent(state, textAfter) {
      const trimmed = textAfter.trim();
      const closes = decrease.some((token) => trimmed.startsWith(token));
      return Math.max(0, state.depth - (closes ? 1 : 0)) * unit;
    },
    languageData: {
      ...(line !== undefined && line !== '' ? { commentTokens: { line, ...(block ? { block: { open: block[0], close: block[1] } } : {}) } } : {}),
      ...(line === undefined && block !== undefined ? { commentTokens: { block: { open: block[0], close: block[1] } } } : {}),
      ...(brackets.length > 0 ? { closeBrackets: { brackets: brackets.map((pair) => pair[0]) } } : {}),
    },
    tokenTable: TOKEN_TABLE,
  };
}

/** [language] as the editor extensions that colour and indent it. */
export function languageExtensionOf(language: ContributedLanguage): Extension {
  const parser = languageParser(language.spec);
  const unit = language.spec.indent?.unit ?? 2;
  return [new LanguageSupport(StreamLanguage.define(parser)), indentUnit.of(' '.repeat(unit))];
}
