# frozen_string_literal: true

require "flexr/importer"

# The whole text of each import, so that no rule, state, or warning changes unnoticed.
RSpec.describe "imported flex specifications" do
  def import(name, text)
    Dir.mktmpdir do |directory|
      path = File.join(directory, name)
      File.binwrite(path, text)
      Flexr::Importer.import(path)
    end
  end

  def imported(text)
    result = import("scanner.l", text)
    expect(result.complete?).to be(result.warnings.grep_v(/\Adropped line counter|\Aafter yymore/).empty?)
    source = result.source.lines.drop(1).join.delete_suffix("%%\nclass Lexer < Flexr::Lexer\nend\n")
    source + result.warnings.map { |warning| "warning: #{warning}\n" }.join
  end

  it "keeps comments and code, and reports declarations without a Flexr form" do
    expect(imported(<<~LEX)).to eq(<<~FLEXR)
      %{
      int n;
      %}
      /* note */
      %top {
      #include <a.h>
      }
      %p 5000
      %pointer
      %array
      %s MORE
      %x BODY OTHER
      %token A B
      %token C
      %unknown thing
      %option noyywrap foo="b c" bar
      D [0-9]
      !x
      %%
      {D}  return A;
      %%
      int main() {}
      %%
      more
    LEX
        # Imported declaration:
        # %{
        # int n;
        # %}
        # Imported declaration:
        # /* note */
        # Imported declaration:
        # %top {
        # #include <a.h>
        # }
        # Imported declaration:
        # !x
        # Imported footer:
        # 
        # int main() {}
        # %%
        # 
        # more
      %emits A B C
      %s MORE
      %x BODY
      %x OTHER
      %%
      (?:[0-9])  emit :A
      warning: unsupported flex declaration: %unknown thing
      warning: unsupported flex option foo="b c"
      warning: unsupported flex option bar
    FLEXR
  end

  it "skips comments between rules, and reports code between rules" do
    expect(imported(<<~LEX)).to eq(<<~FLEXR)
      %%
      a  return A;
      %{
        code();
      %}
      b  return B;
      /* one
       two */
      c  return C;
      %{
        code();
    LEX
      %%
      a  emit :A
      b  emit :B
      c  emit :C
      warning: C code between rules is not imported: %{
      warning: C code between rules is not imported: %{
    FLEXR
  end

  it "reads state blocks and shared actions, and reports an action without an end" do
    expect(imported(<<~LEX)).to eq(<<~FLEXR)
      %x S T
      %%
      <S>
      <T>x  return X;
      <S>{
      a |
      b  { if (x) {
       } }
      }
      <S>
      <S>z  return Z;
      <T>

      { /* open */
      y  return Y;
      }
      c  { /* { */ return C;
    LEX
      %x S
      %x T
      %%
      <S>(?:)  skip
      <T>x  emit :X
      <S>a  raise "FLEXR-TODO: translate imported action: if (x) { }"
      <S>b  raise "FLEXR-TODO: translate imported action: if (x) { }"
      <S>(?:)  skip
      <S>z  emit :Z
      <T>y  emit :Y
      c  raise "FLEXR-TODO: translate imported action: {   return C;"
      warning: pattern matches only an empty string: 
      warning: FLEXR-TODO: manual action translation required: if (x) { }
      warning: pattern matches only an empty string: 
      warning: unterminated flex action
      warning: FLEXR-TODO: manual action translation required: {   return C;
    FLEXR
  end

  it "gives rules the states of their prefixes" do
    expect(imported(<<~LEX)).to eq(<<~FLEXR)
      %x S T
      %s U
      %%
      <S,T>a  return A;
      <S,T,U,INITIAL>b  return B;
      <*>c  return C;
      d  return D;
      <U>e  return E;
      <T><<EOF>>  return STOP;
      <<EOF>>  ;
    LEX
      %x S
      %x T
      %s U
      %%
      <S,T>a  emit :A
      <*>b  emit :B
      <*>c  emit :C
      d  emit :D
      <U>e  emit :E
      <T><<EOF>>  emit :STOP
      <initial,S,U><<EOF>>  skip
    FLEXR
  end

  it "adds an action at the end of input only to states without one" do
    expect(imported(<<~LEX)).to eq(<<~FLEXR)
      %x S
      %%
      <*><<EOF>>  return ALL;
      <<EOF>>  return REST;
    LEX
      %x S
      %%
      <*><<EOF>>  emit :ALL
    FLEXR
  end

  it "keeps an inclusive state without rules for only the initial state" do
    expect(imported(<<~LEX)).to eq(<<~FLEXR)
      %s U V
      %%
      <INITIAL,U,V>a  return A;
      b  return B;
      <U>c  return C;
    LEX
      %s U
      %s V
      %%
      <*>a  emit :A
      b  emit :B
      <U>c  emit :C
    FLEXR
  end

  it "separates the initial state from an inclusive state" do
    expect(imported(<<~LEX)).to eq(<<~FLEXR)
      %s U
      %%
      a  return A;
      <INITIAL>b  return B;
      <<EOF>>  return 0;
    LEX
      %x U
      %%
      <*>a  emit :A
      b  emit :B
      <*><<EOF>>  skip
    FLEXR
  end

  it "expands definitions and reports names without one" do
    expect(imported(<<~LEX)).to eq(<<~'FLEXR')
      A ^x
      B y$
      C a|b
      N {C}n
      L0 {L1}
      L1 {L0}
      %%
      {A}y  return A;
      x{B}  return B;
      ^{C}  return C;
      ^c|d  return CD;
      ^c  return JC;
      {N}  return N;
      a/{C}  return TAIL;
      {Z}  return Z;
      {L0}  return L;
    LEX
      %%
      ^xy  emit :A
      xy/\n  emit :B
      ^(?:(?:a|b))  emit :C
      ^(?:c|d)  emit :CD
      ^c  emit :JC
      (?:(?:a|b)n)  emit :N
      a/a|b  emit :TAIL
      {Z}  emit :Z
      (?:(?:(?:(?:(?:(?:(?:(?:(?:(?:{L0}))))))))))  emit :L
      warning: unresolved flex macro in {Z}
      warning: unresolved flex macro in {L0}
    FLEXR
  end

  it "translates quoted text and escapes" do
    expect(imported(<<~'LEX')).to eq(<<~'FLEXR')
      %%
      "ab"{2}  return AB2;
      "a"{2}  return A2;
      "ab"c  return ABC;
      ""x  return EX;
      "\x41\101\n\q"  return ESC;
      \x41\101\n\t\q\/  return ESC2;
      "é"/"ü"  return U8;
      "unfinished  return U;
    LEX
      %%
      (?:ab){2}  emit :AB2
      a{2}  emit :A2
      abc  emit :ABC
      x  emit :EX
      AA\nq  emit :ESC
      AA\n\tq\/  emit :ESC2
      é/ü  emit :U8
      \"unfinished  emit :U
      warning: unterminated quoted flex pattern: "unfinished
    FLEXR
  end

  it "translates character classes and their sets" do
    expect(imported(<<~'LEX')).to eq(<<~'FLEXR')
      %%
      [^]a]  return NC;
      [^\n\x5d\-&[:Alpha:][]  return NC2;
      [a-f]{+}[0-9]{-}[bc]  return SETS;
      (?i:[a-f]{-}[bC]a)[a-f]{-}[b]  return CASE;
      (?i:a(?-i:[a-c]{-}[b])[a-c]{-}[b])[a-c]{-}[b]  return NESTED;
      (?s:.)  return ANY;
      (?x:a b(?-x: c d) e )f  return SPACES;
      (?x:a (b c) d)e  return GROUP;
      (?# note )z  return Z;
    LEX
      %%
      [^\]a]  emit :NC
      [^\n\]\-\&[:alpha:]\[]  emit :NC2
      [[[a-f][0-9]]&&[^[bc]]]  emit :SETS
      (?i:[[[a-f]&&[^[bC]]&&[^a-zA-Z]]adefADEF]a)[[a-f]&&[^[b]]]  emit :CASE
      (?i:a(?-i:[[a-c]&&[^[b]]])[[[a-c]&&[^[b]]&&[^a-zA-Z]]acAC])[[a-c]&&[^[b]]]  emit :NESTED
      (?m:.)  emit :ANY
      (?:ab(?:\ c\ d)e)f  emit :SPACES
      (?:a(?:bc)d)e  emit :GROUP
      z  emit :Z
    FLEXR
  end

  it "keeps only the matches that consume input" do
    expect(imported(<<~LEX)).to eq(<<~'FLEXR')
      %%
      a$  return LAST;
      a/b*  return TAIL;
      a/b+  return TAIL1;
      a{2}{3}  return R;
      a{0}b  return R0;
      a{0,2}  return R02;
      (a?){2}  return RQ;
      (a*b?){2,}  return RQ2;
      (a|b*)+  return RS;
      (a*){0,1}  return R01;
      a??b  return LAZY;
      x{1,1}*  return X11;
    LEX
      %%
      a/\n  emit :LAST
      a/b+  emit :TAIL
      a  emit :TAIL
      a/b+  emit :TAIL1
      (?:a{2}){3}  emit :R
      a{0}b  emit :R0
      a{1,2}  emit :R02
      (?:a){1,2}  emit :RQ
      (?:a+b?|b)+  emit :RQ2
      (?:a|b+)+  emit :RS
      (?:a+)  emit :R01
      (?:a?)?b  emit :LAZY
      (?:x{1,1})+  emit :X11
    FLEXR
  end

  it "translates the actions of flex" do
    expect(imported(<<~'LEX')).to eq(<<~'FLEXR')
      %x S
      %%
      a  { return yytext[0]; }
      b  { return *yytext; }
      c  { return '\n'; }
      d  { return ('d'); }
      e  { yyless(1); return E; }
      f  { yyless(yyleng - 1); }
      g  { yymore(); }
      h  { BEGIN 0; return H; }
      i  { BEGIN(S); return I; }
      j  { yylval.x = yytext; return J; }
      k  { yylval->y = atol(yytext); return K; }
      l  { yylval = strtol(yytext, NULL, 8); return(L); }
      m  { yylval = strtoul(yytext, 0, 10); return M; }
      n  { yylval = strtod(yytext, NULL); return N; }
      o  { yylval = -3; return O; }
      p  { yylval = xstrdup(yytext); return P; }
      q  { yylval = (long) x; return Q; }
      r  { yylineno++; }
      s  { value(yylineno); }
      t  { return; }
      u  { break; }
      v  { continue; }
      w  { ECHO; return W; }
      x  { yyterminate(); }
      y  { return 0; }
      z  { REJECT; }
      A  ;
      B
      C  { ; }
      D  { printf("return X; yytext"); }
      <S>a  { yy_push_state(S); }
      <S>b  { yy_pop_state(); }
      <S>c  { yy_push_state(INITIAL); }
      <<EOF>>  { return 0; }
      <S><<EOF>>  { yyterminate(); }
    LEX
      %x S
      %%
      a  emit text[0]
      b  emit text[0]
      c  emit "\n"
      d  emit 'd'
      e  less(1); emit :E
      f  less(text.bytesize - 1)
      g  more
      h  begin_state :initial; emit :H
      i  begin_state :S; emit :I
      j  emit :J, text
      k  emit :K, text.to_i
      l  emit :L, text.to_i(8)
      m  emit :M, text.to_i
      n  emit :N, text.to_f
      o  emit :O, -3
      p  emit :P, text
      q  raise "FLEXR-TODO: translate imported action: yylval = (long) x; return Q;"
      r  skip
      s  value(lineno)
      t  skip
      u  skip
      v  skip
      w  echo; emit :W
      x  raise "FLEXR-TODO: translate imported action: yyterminate();"
      y  raise "FLEXR-TODO: translate imported action: return 0;"
      z  reject!
      A  skip
      B  skip
      C  skip
      D  raise "FLEXR-TODO: translate imported action: printf(\"return X; yytext\");"
      <S>a  push_state :S
      <S>b  pop_state
      <S>c  push_state :initial
      <*><<EOF>>  skip
      <S><<EOF>>  skip
      %%
      class Lexer < Flexr::Lexer
        def value(*)
          raise "FLEXR-TODO: write the function value in Ruby"
        end
      end
      warning: FLEXR-TODO: manual action translation required: yylval = (long) x; return Q;
      warning: dropped line counter yylineno; the lexer tracks lineno
      warning: FLEXR-TODO: write the function value as a method of the lexer
      warning: FLEXR-TODO: manual action translation required: yyterminate();
      warning: FLEXR-TODO: manual action translation required: return 0;
      warning: FLEXR-TODO: manual action translation required: printf("return X; yytext");
      warning: after yymore, yyless counts the kept text too, but less counts only the current match; review the less calls
    FLEXR
  end

  it "rejects other formats" do
    expect { import("scanner.l", "a  return A;\n") }.to raise_error(Flexr::CompileError, "flex specification must contain a %% rule separator")
    expect { import("scanner.txt", "%%\n") }
      .to raise_error(Flexr::Importer::UnsupportedFormatError, "import expects a flex .l or rexical .rex file")
    expect { Flexr::Importer.import("scanner.l", from: :oedipus_lex) }
      .to raise_error(Flexr::Importer::UnsupportedFormatError, "oedipus_lex import expects a .rex file")
    expect { Flexr::Importer.import("scanner.rex", from: :other) }.to raise_error(ArgumentError, "unsupported import format: :other")
  end

  # These patterns have no DFA, so the importer tries inputs made of their characters.
  {
    ['(a|b)\1', '(a|b)\1c'] => ["aac", 2, 3], ['(?<q>k)\k<q>', "kk[^k]"] => ["kkl", 2, 3], ["a(?=b)", "ab"] => ["ab", 1, 2],
    ['(z)\1', 'zz\n'] => ["zz\n", 2, 3], ['(q)\1', 'q{4}'] => ["qqqq", 2, 4], ["foo", '(f)oo\1?bar'] => ["foobar", 3, 6],
    ['(\d)\1', '\d+'] => ["000", 2, 3], ['(!)\1', '!!\x23'] => ["!!#", 2, 3], ['(z)\1c', '(z)\1'] => nil, ['(z)\1', "a"] => nil, ['(z)\1', "z{2}"] => nil
  }.each do |patterns, (input, first, second)|
    it "compares the Rexical rules #{patterns.join(' and ')} by trying inputs" do
      warnings = import("scanner.rex", "class A\nrule\n#{patterns.map { |pattern| "  #{pattern} { [:X, text] }\n" }.join}end\n").warnings
      expect(warnings.grep(/counterexample/)).to eq([*(input && "Rexical rules 0 and 1 differ under first-match vs longest-match: " \
                                                                "#{input.inspect} is a counterexample; first-match selects rule 0 (#{first} bytes), " \
                                                                "while longest-match selects rule 1 (#{second} bytes)")])
    end
  end
end
