# frozen_string_literal: true

RSpec.describe "Unicode source generation" do
  it "recognizes and case-folds Beria Erfe letters added in Unicode 17" do
    capital = "\u{16EA0}"
    lowercase = "\u{16EBB}"

    expect(Flexr.compile_pattern(/\p{Lu}/).accept?(capital)).to be(true)
    expect(Flexr.compile_pattern(/\u{16EA0}/i).accept?(lowercase)).to be(true)
  end

  it "applies replacement and insertion offsets in bytes while preserving UTF-8" do
    rewritten = Flexr::Source::Passthrough.rewrite("前abc後", [[3, 6, "語"]], insertion: 6, payload: "界")
    expect(rewritten).to eq("前語界後")
    expect(rewritten.encoding).to eq(Encoding::UTF_8)
    expect(rewritten.valid_encoding?).to be(true)
    expect(Flexr::Source::Passthrough.insert_after_preamble("# frozen_string_literal: true\n前\n", "語\n"))
      .to eq("# frozen_string_literal: true\n語\n前\n")
  end

  it "keeps an insertion in place when edits before and after it change the length" do
    source = "a\n  bb\ncc dd\nee\n"
    rewrite = ->(edits, insertion) { Flexr::Source::Passthrough.rewrite(source, edits, insertion: insertion, payload: "|") }
    expect(rewrite.call([[10, 12, "D"], [0, 1, "AAA"]], 7)).to eq("AAA\n  bb\n|cc D\nee\n")
    expect(rewrite.call([[7, 9, "C"]], 7)).to eq("a\n  bb\n|C dd\nee\n")
    # A removal also takes the indentation before it, unless the insertion is there.
    expect(rewrite.call([[4, 7, ""]], 7)).to eq("a\n|cc dd\nee\n")
    expect(rewrite.call([[4, 7, ""]], 4)).to eq("a\n  |cc dd\nee\n")
    expect(rewrite.call([[10, 13, ""]], 13)).to eq("a\n  bb\ncc |ee\n")
    expect(rewrite.call([[0, 2, ""]], 16)).to eq("  bb\ncc dd\nee\n|")
    expect(rewrite.call([[0, 2, "A"], [2, 4, "B"]], 16)).to eq("ABbb\ncc dd\nee\n|")
    [[[0, 3, "A"], [2, 4, "B"]], [[2, 4, "B"], [8, 9, "C"], [0, 3, "A"]]].each do |edits|
      expect { rewrite.call(edits, 0) }.to raise_error(ArgumentError, "overlapping source edits")
    end
    expect([0, 2, 4, 6, 7, 10].map { |offset| Flexr::Source::Passthrough.indentation(source, offset) }).to eq(["", "", "  ", "  ", "", ""])
  end

  [false, true].each do |standalone|
    it "preserves Unicode actions and surrounding constants with standalone=#{standalone}" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "lexer.flexr")
        source = <<~RUBY
          %%
          é  emit :WORD, "あ"
          %%
          class UnicodeGenerationFixture < Flexr::Lexer
            NOTE = "日本語"
          end
        RUBY
        File.binwrite(path, source)
        generated = Flexr::Generator.new(path, options: { standalone: standalone }).generate
        scope = Flexr::Source.load_ruby(generated)
        expect(scope::UnicodeGenerationFixture::NOTE).to eq("日本語")
        expect(scope::UnicodeGenerationFixture.new("é").tokens).to eq([[:WORD, "あ"]])
        expect(generated.encoding).to eq(Encoding::UTF_8)
      end
    end
  end
end
