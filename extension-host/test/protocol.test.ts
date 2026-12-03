import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

import { checkLine, checkMessage, MAX_LINE_CHARS, type Side } from '../src/protocol';

const here = dirname(fileURLToPath(import.meta.url));
const fixtures = join(here, 'fixtures', 'protocol');

interface Fixture {
  from: Side;
  message: unknown;
  code?: string;
}

function load(kind: 'valid' | 'invalid'): Array<[string, Fixture]> {
  const dir = join(fixtures, kind);
  return readdirSync(dir)
    .filter((name) => name.endsWith('.json'))
    .sort()
    .map((name) => [name, JSON.parse(readFileSync(join(dir, name), 'utf8')) as Fixture]);
}

describe('shared protocol fixtures (the Dart side runs the same files)', () => {
  it.each(load('valid'))('accepts %s', (_name, fixture) => {
    const result = checkMessage(fixture.message, fixture.from);
    expect(result.ok, result.ok ? '' : result.message).toBe(true);
  });

  it.each(load('invalid'))('refuses %s with its code', (_name, fixture) => {
    const result = checkMessage(fixture.message, fixture.from);
    expect(result.ok).toBe(false);
    if (!result.ok) expect(result.code).toBe(fixture.code);
  });

  it('has the same number of cases as the Dart test expects', () => {
    expect(load('valid').length).toBe(18);
    expect(load('invalid').length).toBe(28);
  });
});

describe('line checks', () => {
  it('refuses a line that is not JSON', () => {
    const result = checkLine('{"v":1,', 'app');
    expect(result).toMatchObject({ ok: false, code: 'bad_json' });
  });

  it('refuses a line over 2 MiB before parsing it', () => {
    const result = checkLine(`"${'x'.repeat(MAX_LINE_CHARS)}"`, 'app');
    expect(result).toMatchObject({ ok: false, code: 'too_large' });
  });

  it('refuses a number that is not finite in a value', () => {
    const result = checkMessage(
      { v: 1, id: 1, type: 'response', payload: { ok: true, value: Number.NaN } },
      'app',
    );
    expect(result).toMatchObject({ ok: false, code: 'bad_payload' });
  });
});
