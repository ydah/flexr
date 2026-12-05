# frozen_string_literal: true

require_relative "../tools/regexp_corpus"

RSpec.describe "regexp corpus" do
  it "expands Rexical macros and preserves specification-wide flags and rule counts" do
    source = <<~REX
      class Rex
      option
        ignorecase
      macro
        WORD [a-z]+
      rule
        :up {WORD} { [:word, text] }
        {WORD}
        .+?
      end
    REX

    counts = RegexpCorpus.measure_rex(source, :rexical)
    expect(counts).to include(accepted: 2, rejected: 1, excluded: 0, measured: 3)
    expect(counts.fetch(:rejection_reasons).keys).to include("FLEXR-E014")
  end

  it "counts unresolved Oedipus interpolation once and keeps rules that follow it" do
    source = <<~'REX'
      class Rex
      macros
        WORD /[a-z]+/
      rules
        /#{unknown(
          42
        )}/o
        :state /#{WORD}/o { handle }
        /[0-9]+/
      end
    REX

    expect(RegexpCorpus.measure_rex(source, :oedipus_lex)).to include(accepted: 2, rejected: 0, excluded: 1, measured: 2)
  end
end
