// flexr JavaScript runtime. Generated modules embed this file after SPEC.
// It mirrors the Ruby longest-match scan for portable specifications:
// Flexr::Runtime::Interpreter#scan_fixed_source and
// Flexr::Runtime#handle_unmatched_byte.

const FLEXR_ENCODER = new TextEncoder();
const FLEXR_DECODER = new TextDecoder("utf-8", { ignoreBOM: true });
const FLEXR_ERROR_MODES = ["raise", "token", "panic"];
const FLEXR_MAX_BYTES = 16 * 1024 * 1024;
const FLEXR_INTEGERS = {
  2: [/^[\t\n\v\f\r ]*([+-]?)(?:0b)?([01]+(?:_[01]+)*)/i, "0b"],
  8: [/^[\t\n\v\f\r ]*([+-]?)(?:0o)?([0-7]+(?:_[0-7]+)*)/i, "0o"],
  10: [/^[\t\n\v\f\r ]*([+-]?)(?:0d)?([0-9]+(?:_[0-9]+)*)/i, ""],
  16: [/^[\t\n\v\f\r ]*([+-]?)(?:0x)?([0-9a-f]+(?:_[0-9a-f]+)*)/i, "0x"],
};
const FLEXR_DECIMAL = /^[\t\n\v\f\r ]*[+-]?(?:[0-9](?:_?[0-9])*(?:\.(?:[0-9](?:_?[0-9])*)?)?|\.[0-9](?:_?[0-9])*)(?:[eE][+-]?[0-9](?:_?[0-9])*)?/;

class FlexrLexError extends Error {
  constructor(message, { code, byteOffset, state }) {
    super(message);
    this.name = "FlexrLexError";
    this.code = code;
    this.byteOffset = byteOffset;
    this.state = state;
  }
}

function flexrBytes(base64) {
  const binary = atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let index = 0; index < binary.length; index += 1) bytes[index] = binary.charCodeAt(index);
  return bytes;
}

function flexrInts(width, base64) {
  const bytes = flexrBytes(base64);
  const view = new DataView(bytes.buffer);
  const values = new Int32Array(bytes.length / width);
  for (let index = 0; index < values.length; index += 1) {
    values[index] = width === 2 ? view.getInt16(index * 2, true) : view.getInt32(index * 4, true);
  }
  return values;
}

// Returns the length of the valid UTF-8 sequence at index, or 0.
function flexrUtf8Length(bytes, index) {
  const first = bytes[index];
  if (first === undefined) return 0;
  if (first <= 0x7f) return 1;
  let length;
  let low = 0x80;
  let high = 0xbf;
  if (first >= 0xc2 && first <= 0xdf) length = 2;
  else if (first >= 0xe0 && first <= 0xef) {
    length = 3;
    if (first === 0xe0) low = 0xa0;
    if (first === 0xed) high = 0x9f;
  } else if (first >= 0xf0 && first <= 0xf4) {
    length = 4;
    if (first === 0xf0) low = 0x90;
    if (first === 0xf4) high = 0x8f;
  } else return 0;
  if (index + length > bytes.length) return 0;
  const second = bytes[index + 1];
  if (second < low || second > high) return 0;
  for (let offset = 2; offset < length; offset += 1) {
    if ((bytes[index + offset] & 0xc0) !== 0x80) return 0;
  }
  return length;
}

function flexrValidUtf8(bytes) {
  let index = 0;
  while (index < bytes.length) {
    const length = flexrUtf8Length(bytes, index);
    if (length === 0) return false;
    index += length;
  }
  return true;
}

function flexrCharacterLabel(bytes, start) {
  if (bytes[start] < 0x80) return "";
  const [character] = FLEXR_DECODER.decode(bytes.subarray(start, start + 4));
  const replaced = character === "\ufffd" && !(bytes[start] === 0xef && bytes[start + 1] === 0xbf && bytes[start + 2] === 0xbd);
  return replaced ? "" : ` of "${character}" (U+${character.codePointAt(0).toString(16).toUpperCase().padStart(4, "0")})`;
}

function flexrByteLabel(byte) {
  if (byte >= 0x20 && byte < 0x7f && byte !== 0x22 && byte !== 0x5c) return `"${String.fromCharCode(byte)}"`;
  return `"\\x${byte.toString(16).toUpperCase().padStart(2, "0")}"`;
}

function flexrNumberOption(options, name, fallback) {
  const value = options[name] ?? fallback;
  if (value !== null && (!Number.isSafeInteger(value) || value < 0)) {
    throw new TypeError(`${name} must be a non-negative safe integer`);
  }
  return value;
}

function flexrValue(bytes) {
  return flexrValidUtf8(bytes) ? FLEXR_DECODER.decode(bytes) : bytes.slice();
}

// String#to_i as a number, or as a BigInt outside the safe integer range.
function flexrInteger(text, base) {
  const [pattern, prefix] = FLEXR_INTEGERS[base];
  const match = text.match(pattern);
  if (!match) return 0;
  const digits = prefix + match[2].replaceAll("_", "");
  const number = Number(digits);
  if (Number.isSafeInteger(number)) return match[1] === "-" && number !== 0 ? -number : number;
  return match[1] === "-" ? -BigInt(digits) : BigInt(digits);
}

function flexrAllChannels(channels) {
  if (channels !== "default" && channels !== "all") throw new TypeError("channels must be default or all");
  return channels === "all";
}

// The part of items, a string or an array, that Ruby selects with an index, a start and length, or a range.
function flexrSlice(items, [kind, first, last, exclusive]) {
  const length = items.length;
  let start = first ?? 0;
  if (start < 0) start += length;
  if (start < 0 || start > length) return null;

  let end;
  if (kind === "range") {
    end = last ?? length;
    if (end < 0) end += length;
    if (last !== null && !exclusive) end += 1;
  } else if (last === undefined) {
    if (start === length) return null;
    end = start + 1;
  } else {
    if (last < 0) return null;
    end = start + last;
  }
  return items.slice(start, Math.max(start, end));
}

function flexrSliceText(text, operand) {
  return /[\ud800-\udfff]/.test(text) ? flexrSlice([...text], operand)?.join("") ?? null : flexrSlice(text, operand);
}

function flexrChangeCase(text, table) {
  let result = "";
  for (const character of text) result += table[character.codePointAt(0)] ?? character;
  return result;
}

function flexrConvert(text, kind, operand, spec) {
  switch (kind) {
  case 2: return Number(text.match(FLEXR_DECIMAL)?.[0].replaceAll("_", "") || "0");
  case 3: return flexrChangeCase(text, spec.upper);
  case 7: return flexrInteger(text, operand);
  case 8: return Symbol.for(text);
  case 9: return flexrSliceText(text, operand);
  case 10: return flexrChangeCase(text, spec.lower);
  case 11:
    return operand.reduce((value, [step, argument]) => {
      if (value === null) throw new TypeError("cannot convert a slice outside the matched text");
      return flexrConvert(value, step, argument, spec);
    }, text);
  case 12: return text.replace(operand.pattern ??= new RegExp(operand[0], operand[1]), () => operand[2]);
  case 13: return /[\ud800-\udfff]/.test(text) ? [...text].length : text.length;
  default: throw new TypeError(`invalid portable value operation: ${kind}`);
  }
}

// The rule that wins in each state, or null if a match can depend on more than the state.
function flexrWinners({ accepts, shortest, trailers, lookaheads }, rules) {
  if (shortest || trailers || lookaheads) return null;
  if (accepts.some((row) => row.some(([, , bolOnly, condition]) => bolOnly || (condition ?? false) !== false))) return null;
  return Int32Array.from(accepts, (row) => row.reduce((best, [rule]) => (
    best < 0 || rules[rule][6] < rules[best][6] ? rule : best), -1));
}

function flexrDecodeMachine(data, rules = null) {
  return {
    ...data,
    winners: rules && flexrWinners(data, rules),
    ec: flexrBytes(data.ec),
    next: flexrInts(data.width, data.next),
  };
}

class FlexrLexer {
  #spec;
  #bytes;
  #source;
  #sourceByte = 0;
  #sourceUnit = 0;
  #position = 0;
  #state = "initial";
  #stack = [];
  #eof = new Set();
  #trivia = [];
  #errorMode;
  #maxStateStack;
  #maxTokenSize;
  #maxLookaheadSize;
  #maxSteps;
  #steps = 0;
  #signal;
  #validInput;
  #recovering = false;
  #utf16 = null;
  #lines = null;
  #left = new Map();
  #memo = new Map();
  #predicateMemo = new Map();

  constructor(spec, input, options = {}) {
    if (typeof input === "string") this.#bytes = FLEXR_ENCODER.encode(input);
    else if (input instanceof Uint8Array) this.#bytes = input.slice();
    else throw new TypeError("flexr input must be a string or Uint8Array");
    this.#errorMode = options.errorMode ?? "raise";
    if (!FLEXR_ERROR_MODES.includes(this.#errorMode)) throw new TypeError(`unsupported errorMode: ${this.#errorMode}`);
    this.#maxStateStack = flexrNumberOption(options, "maxStateStack", 1024);
    this.#maxTokenSize = flexrNumberOption(options, "maxTokenSize", FLEXR_MAX_BYTES);
    this.#maxLookaheadSize = flexrNumberOption(options, "maxLookaheadSize", this.#maxTokenSize);
    this.#maxSteps = flexrNumberOption(options, "maxSteps", null);
    this.#signal = options.signal;
    this.#spec = spec;
    this.#validInput = flexrValidUtf8(this.#bytes);
    this.#source = this.#validInput ? FLEXR_DECODER.decode(this.#bytes) : null;
  }

  get state() {
    return this.#state;
  }

  get byteOffset() {
    return this.#position;
  }

  get bytes() {
    return this.#bytes.slice();
  }

  beginState(name) {
    if (!Object.hasOwn(this.#spec.states, name)) throw new TypeError(`undefined state: ${name}`);
    this.#state = name;
  }

  nextToken() {
    return this.#nextToken(false);
  }

  *eachToken({ channels = "default" } = {}) {
    const all = flexrAllChannels(channels);
    for (let token = this.#nextToken(all); token !== null; token = this.#nextToken(all)) yield token;
  }

  tokens({ channels = "default" } = {}) {
    const all = flexrAllChannels(channels);
    const tokens = [];
    for (let token = this.#nextToken(all); token !== null; token = this.#nextToken(all)) tokens.push(token);
    return tokens;
  }

  #nextToken(allChannels) {
    for (;;) {
      this.#step();
      const start = this.#position;
      let token;
      if (start === this.#bytes.length) {
        const rule = Object.hasOwn(this.#spec.eof, this.#state) ? this.#spec.eof[this.#state] : null;
        if (!rule || this.#eof.has(this.#state)) {
          this.#trivia = [];
          return null;
        }
        this.#eof.add(this.#state);
        token = this.#execute(rule, start, start);
      } else {
        const match = (this.#validInput || flexrUtf8Length(this.#bytes, start))
          ? this.#scan(this.#machine(), start) : null;
        if (match) {
          this.#position = match.end;
          token = this.#execute(this.#spec.rules[match.rule], start, match.end);
        } else {
          token = this.#unmatched(start);
        }
      }
      if (!token) continue;
      if (token.channel !== "default") {
        this.#trivia.push(token);
        if (allChannels) return token;
      } else {
        token.leadingTrivia = this.#trivia;
        this.#trivia = [];
        return token;
      }
    }
  }

  // The text of a match. Matches come in input order, so each byte is counted once.
  #lexeme(start, end) {
    const source = this.#source;
    const bytes = this.#bytes;
    if (source === null || (bytes[start] & 0xc0) === 0x80) return FLEXR_DECODER.decode(bytes.subarray(start, end));
    if (source.length === bytes.length) return source.slice(start, end);

    const first = this.#sourceUnitAt(start);
    return source.slice(first, this.#sourceUnitAt(end));
  }

  #sourceUnitAt(offset) {
    const bytes = this.#bytes;
    let unit = this.#sourceUnit;
    for (let index = this.#sourceByte; index < offset; index += 1) {
      const byte = bytes[index];
      if ((byte & 0xc0) !== 0x80) unit += byte < 0xf0 ? 1 : 2;
    }
    this.#sourceByte = offset;
    this.#sourceUnit = unit;
    return unit;
  }

  #execute(rule, start, end) {
    const operations = rule[4];
    let token = null;
    if (rule[0] === 1) {
      const kind = rule[2];
      const operand = rule[3];
      const text = this.#lexeme(start, end);
      let type = rule[1] === true ? text : rule[1];
      let value;
      switch (kind) {
      case 0: value = text; break;
      case 1: value = operand; break;
      case 4:
        value = flexrSlice(this.#bytes.subarray(start, end), operand);
        if (value) value = flexrValue(value);
        break;
      case 5: value = Symbol.for(operand); break;
      case 6: value = BigInt(operand); break;
      default: value = flexrConvert(text, kind, operand, this.#spec);
      }
      if (rule[7] && Object.hasOwn(this.#spec.keywords, type)) {
        const keywords = this.#spec.keywords[type];
        if (Object.hasOwn(keywords, text)) type = keywords[text];
      }
      token = { type, start, end, value, channel: rule[5] ?? "default", leadingTrivia: [] };
    }
    for (const operation of operations) this.#operate(operation);
    return token;
  }

  [Symbol.iterator]() {
    return this.eachToken();
  }

  text(token) {
    return FLEXR_DECODER.decode(this.#bytes.subarray(token.start, token.end));
  }

  utf16Offset(byteOffset) {
    this.#checkOffset(byteOffset);
    return this.#utf16Table()[byteOffset];
  }

  lineColumn(byteOffset) {
    this.#checkOffset(byteOffset);
    const { lines, columns } = this.#lineTable();
    return { line: lines[byteOffset], column: columns[byteOffset] };
  }

  utf16Range(token) {
    return [this.utf16Offset(token.start), this.utf16Offset(token.end)];
  }

  #start(machine, position, bol) {
    if (!machine.starts) return machine.start;
    if (!machine.left) return machine.starts[position === 0 ? 0 : bol ? 1 : 2];

    let contexts = this.#left.get(machine.left);
    if (!contexts) {
      contexts = new Uint32Array(this.#bytes.length + 1);
      const { transitions, ec } = machine.left;
      for (let offset = 0; offset < this.#bytes.length; offset += 1) {
        contexts[offset + 1] = transitions[contexts[offset]][ec[this.#bytes[offset]]];
      }
      this.#left.set(machine.left, contexts);
    }
    return machine.starts[contexts[position]];
  }

  #memoAllowed(start) {
    const available = this.#bytes.length - start;
    return this.#maxSteps === null && !this.#signal &&
      available <= this.#maxTokenSize && available <= this.#maxLookaheadSize;
  }

  #scan(machine, start, trailing = false) {
    const bytes = this.#bytes;
    const bol = start === 0 || bytes[start - 1] === 0x0a;
    // A lexer that continues after unmatched input can scan the same bytes again from the next one.
    const backup = (this.#recovering && machine.recovery) || machine.backup;
    let state = this.#start(machine, start, bol);
    let cursor = start;
    let best = null;
    if (machine.winners && this.#memoAllowed(start)) {
      // No limit can stop this scan and no condition can reject a match, so the last accepting state wins.
      const { next, ec, classes, winners } = machine;
      let rule = -1;
      let end = start;
      for (;;) {
        const target = cursor === bytes.length ? -1 : next[state * classes + ec[bytes[cursor]]];
        if (target < 0) return rule < 0 ? null : { rule, end, total: end };
        state = target;
        cursor += 1;
        if (backup && backup[state]) break;
        if (winners[state] >= 0 && this.#boundary(cursor)) {
          rule = winners[state];
          end = cursor;
        }
      }
      if (rule >= 0) best = { rule, end, total: end };
    }
    let memo;
    let path = null;

    if (this.#memoAllowed(start) && (trailing || machine.trailers || machine.lookaheads || backup)) {
      const byBOL = this.#memo.get(machine) ?? [new Map(), new Map()];
      this.#memo.set(machine, byBOL);
      memo = byBOL[Number(bol)];
    }
    for (;;) {
      const cachedState = memo && (trailing || machine.trailers || machine.lookaheads || backup?.[state]);
      const key = cachedState ? cursor * machine.accepts.length + state : null;
      if (cachedState && memo.has(key) && (trailing || cursor !== start)) {
        const cached = memo.get(key);
        return this.#foldPath(path, memo, cached, best, trailing);
      }

      const candidate = (trailing || cursor !== start) && this.#boundary(cursor)
        ? this.#accept(machine, state, cursor, start, bol, trailing) : null;
      if (candidate && machine.shortest) return candidate;
      if (cachedState && (trailing || cursor !== start) && !path) path = [];
      if (path) path.push([key, candidate]);
      else if (this.#preferred(candidate, best, trailing)) best = candidate;
      if (cursor === bytes.length) break;

      const target = machine.next[state * machine.classes + machine.ec[bytes[cursor]]];
      if (!trailing || target >= 0) this.#step();
      if (target < 0) break;
      state = target;
      cursor += 1;
      this.#limit(cursor - start, trailing);
    }
    return this.#foldPath(path, memo, null, best, trailing);
  }

  #foldPath(path, memo, suffix, best, trailing) {
    if (path) {
      for (let index = path.length - 1; index >= 0; index -= 1) {
        const [key, candidate] = path[index];
        if (this.#preferred(candidate, suffix, trailing)) suffix = candidate;
        if (key !== null) memo.set(key, suffix);
      }
    }
    return this.#preferred(suffix, best, trailing) ? suffix : best;
  }

  #accept(machine, state, cursor, start, bol, trailing) {
    let best = null;
    const row = machine.accepts[state];
    for (const [rule, , bolOnly, condition] of row) {
      const origin = trailing ? start : cursor;
      if ((!bolOnly || bol) && this.#validEnd(machine, condition, cursor, origin)) {
        const trailer = trailing ? null : this.#trailer(rule);
        const match = trailer ? this.#scan(trailer, cursor, true) : { total: cursor };
        if (match) {
          const candidate = { rule, end: cursor, total: match.total };
          if (machine.shortest || trailing) return candidate;
          if (this.#preferred(candidate, best, false)) best = candidate;
        }
      }
      if (trailing) break;
    }
    return best;
  }

  #preferred(candidate, current, trailing) {
    if (!candidate) return false;
    if (!current) return true;
    if (candidate.total !== current.total) return candidate.total > current.total;
    if (trailing || candidate.rule === current.rule) return candidate.end > current.end;

    const rules = this.#spec.rules;
    return rules[candidate.rule][6] < rules[current.rule][6];
  }

  #validEnd(machine, condition, cursor, origin) {
    if (condition == null || condition === false) return true;
    const byte = this.#bytes[cursor];
    const kind = byte === undefined ? 1 : byte === 0x0a ? 2 : 4;
    if (condition === true) return (kind & 3) !== 0;
    if (typeof condition === "number") return (kind & condition) !== 0;

    const predicate = machine.lookaheads[condition[0]];
    let state = 0;
    let result;
    const memoize = this.#memoAllowed(origin);
    let memo = this.#predicateMemo.get(predicate);
    if (memoize && !memo) {
      memo = new Map();
      this.#predicateMemo.set(predicate, memo);
    }
    const seen = memoize ? [] : null;
    while (true) {
      const row = predicate.transitions[state];
      if (typeof row === "boolean") {
        result = row;
        break;
      }
      const next = this.#bytes[cursor];
      if (next === undefined) {
        result = predicate.eof[state];
        break;
      }
      if (memoize) {
        const key = cursor * predicate.transitions.length + state;
        if (memo.has(key)) {
          result = memo.get(key);
          break;
        }
        seen.push(key);
      }
      this.#step();
      this.#limit(cursor - origin + 1, true);
      state = row[predicate.ec[next]];
      cursor += 1;
    }
    if (seen) for (const key of seen) memo.set(key, result);
    return result;
  }

  #boundary(cursor) {
    return cursor === this.#bytes.length || (this.#bytes[cursor] & 0xc0) !== 0x80 ||
      (!this.#validInput && this.#invalidContinuation(cursor));
  }

  #invalidContinuation(cursor) {
    for (let start = Math.max(0, cursor - 3); start < cursor; start += 1) {
      if (start + flexrUtf8Length(this.#bytes, start) > cursor) return false;
    }
    return true;
  }

  #limit(size, trailing) {
    if (trailing && size > this.#maxLookaheadSize) this.#error("FLEXR-E024", "lookahead exceeds maxLookaheadSize");
    if (!trailing && size > this.#maxTokenSize) this.#error("FLEXR-E012", "token exceeds maxTokenSize");
  }

  #step() {
    if (this.#maxSteps !== null && ++this.#steps > this.#maxSteps) this.#error("FLEXR-E023", "lexer exceeds maxSteps");
    if (this.#signal?.aborted) this.#error("FLEXR-E026", "lexing was cancelled");
  }

  #error(code, message, byteOffset = this.#position) {
    throw new FlexrLexError(message, { code, byteOffset, state: this.#state });
  }

  #unmatched(start) {
    this.#recovering = true;
    this.#position = start + 1;
    if (this.#errorMode === "token") {
      return { type: "error", start, end: start + 1, value: flexrValue(this.#bytes.subarray(start, start + 1)),
        channel: "default", leadingTrivia: [] };
    }
    if (this.#errorMode === "panic") return null;
    this.#error("FLEXR-E000", `unexpected byte ${flexrByteLabel(this.#bytes[start])}${flexrCharacterLabel(this.#bytes, start)}`, start);
  }

  #operate([operation, name]) {
    if (operation === 0) {
      if (this.#stack.length >= this.#maxStateStack) this.#error("FLEXR-E025", "state stack exceeds maxStateStack");
      this.#stack.push(this.#state);
      this.beginState(name);
    } else if (operation === 1) {
      this.#state = this.#stack.pop() ?? "initial";
    } else if (operation === 2) {
      this.beginState(name);
    }
  }

  #machine() {
    const cache = this.#spec.decoded ?? (this.#spec.decoded = []);
    const index = this.#spec.states[this.#state];
    return cache[index] ?? (cache[index] = flexrDecodeMachine(this.#spec.machines[index], this.#spec.rules));
  }

  #trailer(rule) {
    const serialized = this.#spec.trailers[rule];
    if (!serialized) return null;

    const cache = this.#spec.decodedTrailers ?? (this.#spec.decodedTrailers = []);
    return cache[rule] ?? (cache[rule] = flexrDecodeMachine(serialized));
  }

  #checkOffset(byteOffset) {
    if (!Number.isInteger(byteOffset) || byteOffset < 0 || byteOffset > this.#bytes.length) {
      throw new RangeError(`byte offset out of range: ${byteOffset}`);
    }
  }

  #lineTable() {
    if (this.#lines) return this.#lines;
    const bytes = this.#bytes;
    const lines = new Uint32Array(bytes.length + 1);
    const columns = new Uint32Array(bytes.length + 1);
    lines[0] = 1;
    columns[0] = 1;
    // As in Ruby, every byte except a UTF-8 continuation byte starts a column.
    for (let index = 0; index < bytes.length; index += 1) {
      const newline = bytes[index] === 0x0a;
      lines[index + 1] = lines[index] + Number(newline);
      columns[index + 1] = newline ? 1 : columns[index] + Number((bytes[index] & 0xc0) !== 0x80);
    }
    this.#lines = { lines, columns };
    return this.#lines;
  }

  #utf16Table() {
    if (this.#utf16) return this.#utf16;
    const bytes = this.#bytes;
    const table = new Uint32Array(bytes.length + 1);
    let units = 0;
    let index = 0;
    while (index < bytes.length) {
      const length = flexrUtf8Length(bytes, index) || 1;
      for (let offset = 0; offset < length; offset += 1) table[index + offset] = units;
      units += length === 4 ? 2 : 1;
      index += length;
    }
    table[bytes.length] = units;
    this.#utf16 = table;
    return table;
  }
}
