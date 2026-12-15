# frozen_string_literal: true

require "stringio"

RSpec.describe "runtime action diagnostic locations" do
  around do |example|
    Dir.mktmpdir("flexr-action-locations") do |directory|
      @path = File.join(directory, "lexer.flexr")
      @input_path = File.join(directory, "input.txt")
      @input = "é\r\néab"
      File.binwrite(@input_path, @input)
      example.run
    end
  ensure
    Object.send(:remove_const, :ActionDiagnosticFixture) if Object.const_defined?(:ActionDiagnosticFixture, false)
  end

  def write_spec(action, eof: false)
    File.binwrite(@path, <<~RUBY)
      %%
      é|\\r|\\n  skip
      [ab]  #{eof ? 'skip' : action}
      #{"<<EOF>>  #{action}" if eof}
      %%
      class ActionDiagnosticFixture < Flexr::Lexer
      end
    RUBY
  end

  {
    "push :missing" => "FLEXR-E003",
    "begin_state :missing" => "FLEXR-E003",
    "self.state = :missing" => "FLEXR-E003",
    "reject" => "FLEXR-E013"
  }.each do |action, code|
    it "locates #{action} at the current input position after streaming discards" do
      write_spec(action)
      Object.class_eval(Flexr::Source.ruby_source(@path), @path)
      lexer = ActionDiagnosticFixture.new(StringIO.new(@input), filename: @input_path,
                                           chunk_size: 1, retain_input: false)

      expect { lexer.tokens }.to raise_error(Flexr::CompileError) do |error|
        expect(error).to be_instance_of(Flexr::CompileError)
        expect(error.diagnostic.code).to eq(code)
        expect(error.diagnostic.location).to eq([7, 7])
        expect([error.filename, error.byte_pos]).to eq([@input_path, 7])
        expect(lexer.buffer.base_offset).to eq(6)
      end
    end
  end

  it "locates a failing EOF action at the end of the input" do
    write_spec("push :missing", eof: true)
    Object.class_eval(Flexr::Source.ruby_source(@path), @path)

    expect { ActionDiagnosticFixture.new(@input, filename: @input_path).tokens }
      .to raise_error(Flexr::CompileError) do |error|
        expect(error.diagnostic.location).to eq([@input.bytesize, @input.bytesize])
        expect(error.byte_pos).to eq(@input.bytesize)
      end
  end

  it "locates direct calls before and after scanning at the current cursor" do
    write_spec("skip")
    Object.class_eval(Flexr::Source.ruby_source(@path), @path)
    lexer = ActionDiagnosticFixture.new(@input, filename: @input_path)

    expect { lexer.begin_state(:missing) }.to raise_error(Flexr::CompileError) do |error|
      expect(error.diagnostic.location).to eq([0, 0])
    end
    lexer.tokens
    expect { lexer.reject }.to raise_error(Flexr::CompileError) do |error|
      expect(error.diagnostic.location).to eq([@input.bytesize, @input.bytesize])
    end
  end

  def render_runtime_error(action, filename)
    write_spec(action)
    Object.class_eval(Flexr::Source.ruby_source(@path), @path)
    ActionDiagnosticFixture.new(@input, filename: filename).tokens
  rescue Flexr::CompileError => e
    Flexr::CLI.render_error(e, options: Flexr::Options.new(color: :never), path: @path)
  end

  { "push :missing" => "FLEXR-E003", "reject" => "FLEXR-E013" }.each do |action, code|
    it "renders #{code} against the input file when raised in an action" do
      rendered = render_runtime_error(action, @input_path)

      expect(rendered).to include("error[#{code}]", "  --> #{@input_path}:2:3\n", "2 | éab\n", "  |   ^")
      expect(rendered).not_to include(@path)
    end
  end

  it "does not use the specification as input context when the input has no filename" do
    rendered = render_runtime_error("push :missing", nil)

    expect(rendered).to include("error[FLEXR-E003]")
    expect(rendered).not_to include("-->", @path)
  end

  it "keeps static reject errors tied to the specification" do
    write_spec("reject!")
    output = StringIO.new
    errors = StringIO.new
    status = Flexr::CLI.run(["generate", @path, "--backend", "firstmatch", "--color", "never"], out: output, err: errors)
    expect(status).to eq(1)
    expect(output.string).to be_empty
    expect(errors.string).to include("error[FLEXR-E013]", "  --> #{@path}:3:1\n", "3 | [ab]  reject!\n")
    expect(errors.string).not_to include(@input_path)
  end
end
