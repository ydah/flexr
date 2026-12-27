# frozen_string_literal: true

require "flexr/generator"
require "tmpdir"

RSpec.describe "characters in rules of binary lexers" do
  def binary_lexer(backend, pattern, followed_by: nil)
    Class.new(Flexr::Lexer) do
      encoding Encoding::BINARY
      backend backend
      rule(pattern, emit: :HIT, followed_by: followed_by)
      rule(/[\x00-\xff]/n, emit: :OTHER)
    end
  end

  %i[table direct firstmatch].each do |backend|
    it "rejects a character that UTF-8 encodes as several bytes with backend #{backend}" do
      ["é", "日", /é/, /[éb]/, /[^a-é]/, /(?i:é)/, /a(?=é)/].each do |pattern|
        expect { binary_lexer(backend, pattern).compile! }.to raise_error(Flexr::CompileError, /cannot be used with encoding BINARY/) { |error|
          expect(error.diagnostic.code).to eq("FLEXR-E018")
          expect(error.diagnostic.help).to include("in Ruby")
        }
      end
      expect { binary_lexer(backend, "a", followed_by: "é").compile! }.to raise_error(Flexr::CompileError, /BINARY/)
    end

    it "accepts the bytes of the character with backend #{backend}" do
      ["é".b, /\xC3\xA9/n].each do |pattern|
        expect(binary_lexer(backend, pattern).new("é".b).tokens).to eq([[:HIT, "é".b]])
      end
      expect(binary_lexer(backend, /a # é
                                   /x).new("a").tokens).to eq([[:HIT, "a"]])
    end
  end

  it "reports the rule in a rule file, and accepts the form that the help names" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "lexer.flexr")
      source = "%%encoding BINARY\n%%%%\n%s  emit :HIT\n%%%%\nclass BinaryCharacter < Flexr::Lexer\nend\n"
      File.write(path, format(source, '"é"'))
      expect { Flexr::Generator.new(path).generate }.to raise_error(Flexr::CompileError) { |error|
        expect(error.diagnostic.help).to include('\xC3\xA9 in a rule file')
      }

      ['\xC3\xA9', '"\xC3\xA9"'].each do |pattern|
        File.write(path, format(source, pattern))
        scope = Module.new
        scope.module_eval(Flexr::Generator.new(path).generate, path)
        expect(scope.const_get(:BinaryCharacter).new("é".b).tokens).to eq([[:HIT, "é".b]])
      end
    end
  end
end
