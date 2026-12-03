/**
 * The host's entry point: one JSON object per line on stdin, answers on
 * stdout. Everything else an extension prints goes to stderr, so a stray
 * console.log cannot corrupt the protocol.
 */
import { createInterface } from 'node:readline';
import { ExtensionHost } from './host';

const stdout = process.stdout;
const protocolWrite = stdout.write.bind(stdout) as (chunk: string) => boolean;
const toStderr = (...args: unknown[]) => {
  process.stderr.write(`${args.map((arg) => (typeof arg === 'string' ? arg : JSON.stringify(arg))).join(' ')}\n`);
};
console.log = toStderr;
console.info = toStderr;
console.warn = toStderr;
console.error = toStderr;
stdout.write = ((chunk: string | Uint8Array) => process.stderr.write(chunk)) as typeof stdout.write;

const host = new ExtensionHost((line) => {
  protocolWrite(line);
});

const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
lines.on('line', (line) => host.receive(line));
lines.on('close', () => process.exit(0));
