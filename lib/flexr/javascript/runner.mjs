// Runs conformance cases against a generated flexr JavaScript module.
// Usage: node runner.mjs MODULE.mjs < request.json > outcomes.json
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

const lexer = await import(pathToFileURL(process.argv[2]).href);
const request = JSON.parse(readFileSync(0, "utf8"));

function value(item) {
  if (item === null) return { null: true };
  if (typeof item === "string") return { s: item };
  if (typeof item === "symbol") return { sym: Symbol.keyFor(item) };
  if (typeof item === "bigint") return { integer: item.toString() };
  if (typeof item === "number") {
    if (!Number.isFinite(item)) return { number: item.toString() };
    if (Object.is(item, -0)) return { number: "-0" };
    return { n: item };
  }
  if (typeof item === "boolean") return { b: item };
  if (item instanceof Uint8Array) return { bytes: [...item] };
  throw new TypeError(`unexpected token value: ${String(item)}`);
}

const outcomes = request.cases.map((item) => {
  const input = typeof item.input === "string" ? item.input : Uint8Array.from(item.input.bytes);
  const scanner = lexer.createLexer(input, { errorMode: item.error_mode });
  scanner.beginState(item.state);
  const tokens = [];
  const details = (token) => [token.type, token.start, token.end, value(token.value), scanner.text(token),
    token.channel, token.leadingTrivia.map(details)];
  let error = null;
  try {
    for (const token of scanner.eachToken({ channels: item.channels })) tokens.push(details(token));
  } catch (caught) {
    if (!(caught instanceof lexer.FlexrLexError)) throw caught;
    error = { code: caught.code, byte_pos: caught.byteOffset, message: caught.message };
  }
  return { tokens, state: scanner.state, error };
});

process.stdout.write(JSON.stringify(outcomes));
