import { createLexer, FlexrLexError, TOKEN_TYPES, STATES, type Token, type TokenType, type State, type Lexer } from "./lexer.mjs";
const lexer: Lexer = createLexer("let x", { errorMode: "token", signal: new AbortController().signal, maxSteps: null });
for (const token of lexer) {
  switch (token.type) {
    case "WORD": { const s: string = token.value; s.length; break; }
    case "INT": { const n: 1 = token.value; n.toFixed(); break; }
    case "FLOAT": token.value.toFixed(1); break;
    case "BOOL": { const b: boolean = token.value; b; break; }
    case "BIG": token.value + 1n; break;
    case "SYM": token.value.description; break;
    case "Q": if (typeof token.value === "string") token.value.trim(); break;
    case null: token.value.length; break;
    case "error": { const v: string | Uint8Array = token.value; v; break; }
  }
  const [a, b]: [number, number] = lexer.utf16Range(token); a + b;
  for (const trivia of token.leadingTrivia) if (trivia.channel === "trivia") lexer.text(trivia);
}
lexer.beginState("str"); const st: State = lexer.state; const tt: readonly TokenType[] = TOKEN_TYPES; STATES[0]; st; tt;
const all: Token[] = createLexer(new Uint8Array()).tokens({ channels: "all" }); all;
const one: Token | null = lexer.nextToken(); one?.start;
for (const t of lexer.eachToken({ channels: "all" })) t.end;
try { createLexer("!").tokens(); } catch (error) { if (error instanceof FlexrLexError) { const c: string = error.code; c; error.byteOffset + 1; error.message; } }
// @ts-expect-error unknown state
lexer.beginState("none");
// @ts-expect-error unknown mode
createLexer("", { errorMode: "ignore" });
// @ts-expect-error unknown kind
all[0].type === "NOPE";
// @ts-expect-error a number has no trim
for (const t of all) if (t.type === "FLOAT") t.value.trim();
// @ts-expect-error input type
createLexer(12);
