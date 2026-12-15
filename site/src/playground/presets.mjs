export const PRESETS = {
  longest: {
    input: 'if == total',
    source: String.raw`%emits EQ ASSIGN IF IDENT
%%
[ \t\n]+         skip
"=="             emit :EQ
"="              emit :ASSIGN
"if"             emit :IF
[a-z_][a-z0-9_]* emit :IDENT
%%
class Lexer < Flexr::Lexer
end`,
  },
  calculator: {
    input: '12 + 3 * 4',
    source: String.raw`%emits INTEGER PLUS STAR
%%
[ \t\n]+  skip
[0-9]+    emit :INTEGER, text.to_i
"+"       emit :PLUS
"*"       emit :STAR
%%
class Lexer < Flexr::Lexer
end`,
  },
  json: {
    input: '{"ok": true, "count": 2}',
    source: String.raw`%%
[ \t\n]+         skip
[{}:,\[\]]       emit text
true|false|null  emit :KEYWORD
\"[^"\n]*\"      emit :STRING
[0-9]+           emit :NUMBER, text.to_i
%%
class Lexer < Flexr::Lexer
end`,
  },
};
