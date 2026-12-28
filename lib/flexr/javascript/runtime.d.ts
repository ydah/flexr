export interface TokenOf<Type, Value> {
  type: Type;
  /** UTF-8 byte offset of the first byte. */
  start: number;
  /** UTF-8 byte offset after the last byte. */
  end: number;
  value: Value;
  channel: Channel;
  leadingTrivia: Token[];
}

export interface LexerOptions {
  /** What to do with a byte that no rule matches. Default: "raise". */
  errorMode?: "raise" | "token" | "panic";
  maxTokenSize?: number;
  maxLookaheadSize?: number;
  maxStateStack?: number;
  maxSteps?: number | null;
  signal?: AbortSignal;
}

export interface ChannelOptions {
  channels?: "default" | "all";
}

export interface Lexer extends Iterable<Token> {
  readonly state: State;
  /** Byte offset of the next byte to scan. */
  readonly byteOffset: number;
  readonly bytes: Uint8Array;
  beginState(name: State): void;
  nextToken(): Token | null;
  eachToken(options?: ChannelOptions): IterableIterator<Token>;
  tokens(options?: ChannelOptions): Token[];
  text(token: Pick<Token, "start" | "end">): string;
  utf16Offset(byteOffset: number): number;
  utf16Range(token: Pick<Token, "start" | "end">): [number, number];
  /** One-based line and column of a byte offset. The column counts characters. */
  lineColumn(byteOffset: number): { line: number; column: number };
}

export declare class FlexrLexError extends Error {
  readonly code: string;
  readonly byteOffset: number;
  readonly state: State;
}

export declare const TOKEN_TYPES: readonly TokenType[];
export declare const STATES: readonly State[];
export declare function createLexer(input: string | Uint8Array, options?: LexerOptions): Lexer;
