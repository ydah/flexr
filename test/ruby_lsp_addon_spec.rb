# frozen_string_literal: true

require "ruby_lsp/internal"
require "ruby_lsp/test_helper"
require "ruby_lsp/flexr/addon"
require "open3"

RSpec.describe "Ruby LSP flexr add-on" do
  include RubyLsp::TestHelper

  def open_server(source, path: "unsaved.flexr.rb", encodings: nil, &block)
    uri = URI::Generic.from_path(path: File.join(Dir.pwd, path))
    with_server(source.dup, uri, load_addons: false) do |server, opened_uri|
      server.global_state.apply_options(capabilities: { general: { positionEncodings: encodings } })
      addon = RubyLsp::Flexr::Addon.new
      addon.activate(server.global_state, Queue.new)
      RubyLsp::Addon.addons << addon
      begin
        block.call(server, opened_uri)
      ensure
        RubyLsp::Addon.addons.delete(addon)
        addon.deactivate
      end
    end
  end

  it "explains priority and a trivia channel on the same rule hover" do
    source = "class EditorLexer < Flexr::Lexer\n  rule(\"if\", emit: :IF, channel: :comment, priority: 10)\nend\n"
    open_server(source) do |server, uri|
      server.process_message(id: 1, method: "textDocument/hover", params: {
        textDocument: { uri: uri }, position: { line: 1, character: 3 }
      })
      value = pop_result(server).response.contents.value
      expect(value).to include("priority 10", "equal-length matches", ":comment", "trivia")
    end
  end

  it "shows keyword information without executing runtime lexer code" do
    source = <<~RUBY
      raise "must not execute"
      class EditorLexer < Flexr::Lexer
        rule(/[a-z]+/, emit: :IDENT)
        keywords %w[if while], among: :IDENT
      end
    RUBY
    open_server(source) do |server, uri|
      hover = editor_request(server, uri, "hover", position: { line: 3, character: 4 })
      expect(hover.contents.value).to include("Keyword table")
    end
  end

  it "leaves dynamic channel and priority expressions alone" do
    source = <<~RUBY
      class EditorLexer < Flexr::Lexer
        rule("if", channel: choose_channel, priority: dynamic_priority)
      end
    RUBY
    open_server(source) do |server, uri|
      hover = editor_request(server, uri, "hover", position: { line: 1, character: 4 })
      expect(hover&.contents&.value.to_s).not_to include("trivia", "priority")
    end
  end

  def editor_request(server, uri, method, position: nil)
    params = { textDocument: { uri: uri } }
    params[:position] = position if position
    server.process_message(id: 20, method: "textDocument/#{method}", params: params)
    pop_result(server).response
  end

  { "utf-8" => 22, "utf-16" => 20, "utf-32" => 19 }.each do |encoding, column|
    it "jumps from an action to the unsaved state declaration in #{encoding}" do
      source = "class EditorLexer < Flexr::Lexer\r\n  tag = '😀'; state :quoted do\r\n    rule(/q/, skip: true)\r\n  end\r\n" \
        "  rule(/x/) { push :quoted }\r\nend\r\n"
      open_server(source, encodings: [encoding]) do |server, uri|
        definition = editor_request(server, uri, "definition", position: { line: 4, character: 21 })
        locations = JSON.parse(JSON.generate(definition), symbolize_names: true)
        expect(locations).to include(uri: uri.to_s, range: { start: { line: 1, character: column },
                                                              end: { line: 1, character: column + 7 } })
      end
    end
  end

  it "links a quoted state name through self.state= and scopes it to the lexer" do
    source = <<~RUBY
      class Unrelated
        state "quoted" do
        end
      end
      class EditorLexer < Flexr::Lexer
        state :outer, "quoted" do
          rule(/x/, skip: true)
        end
        rule(/y/) { self.state = "quoted" }
      end
    RUBY
    open_server(source) do |server, uri|
      result = editor_request(server, uri, "definition", position: { line: 8, character: 28 })
      expect(JSON.parse(JSON.generate(result), symbolize_names: true)).to include(
        uri: uri.to_s, range: { start: { line: 5, character: 16 }, end: { line: 5, character: 24 } }
      )
    end
    open_server(source, path: "ordinary.rb") do |server, uri|
      result = editor_request(server, uri, "definition", position: { line: 8, character: 28 })
      expect(result).to be_empty
    end
  end

  { "utf-8" => 33, "utf-16" => 31, "utf-32" => 30 }.each do |encoding, column|
    it "completes emit with an exact #{encoding} replacement" do
      source = "class EditorLexer < Flexr::Lexer\n  emits :WORD, :WIDTH, :STRING\n" \
        "  rule(/x/) { tag = '😀'; emit :WI }\nend\n"
      open_server(source, encodings: [encoding]) do |server, uri|
        choices = editor_request(server, uri, "completion", position: { line: 2, character: column + 3 })
        items = choices.select { |choice| choice.label.start_with?(":") }
        tokens = JSON.parse(JSON.generate(items), symbolize_names: true)
        expect(tokens).to match([a_hash_including(
          label: ":WIDTH", textEdit: { range: { start: { line: 2, character: column },
                                               end: { line: 2, character: column + 3 } }, newText: ":WIDTH" }
        )])
      end
    end
  end

  it "answers every request while a lexer is being typed" do
    source = <<~RUBY
      class EditorLexer < Flexr::Lexer
        emits :WORD, "é"
        keywords({ "if" => :IF }, among: :WORD)
        state :quoted, inclusive: true do
          rule(/"/, "'", channel: :x, priority: 1) { pop; emit :WORD, text }
        end
        rule(/q/, emit: :Q) { push :quoted; self.state = "quoted" }
      end
    RUBY
    texts = (0..source.length).flat_map { |length| [source[0, length], source[0, length] + source[(length + 1)..].to_s] }
    failures = texts.each_with_index.filter_map do |text, index|
      before = text[0, index / 2]
      line = before.count("\n")
      column = before[/[^\n]*\z/].length
      open_server(text) do |server, uri|
        failed = %w[hover definition completion documentSymbol].find do |method|
          # A hover is on the last character, the other requests are after it.
          character = method == "hover" ? [column - 1, 0].max : column
          params = { textDocument: { uri: uri }, position: { line: line, character: character } }
          server.process_message(id: 20, method: "textDocument/#{method}", params: params)
          pop_result(server).is_a?(RubyLsp::Error)
        end
        [failed, text] if failed
      end
    end
    expect(failures).to eq([])
  end

  it "completes a bare colon after an unfinished action emit" do
    source = "class EditorLexer < Flexr::Lexer\n  emits :WORD\n  rule(/x/) do\n    emit :\n  end\nend\n"
    open_server(source) do |server, uri|
      choices = editor_request(server, uri, "completion", position: { line: 3, character: 10 })
      expect(choices.map(&:label)).to include(":WORD")
      choice = choices.find { |item| item.label == ":WORD" }
      expect(choice.text_edit.range.start.to_hash).to eq(line: 3, character: 9)
      expect(choice.text_edit.range.end.to_hash).to eq(line: 3, character: 10)
    end
  end

  it "leaves ordinary emit calls alone" do
    source = "class EditorLexer < Flexr::Lexer\n  emits :WORD\n  rule(/x/) { logger.emit :WO }\n" \
      "  def helper; emit :WO; end\nend\n"
    open_server(source) do |server, uri|
      expect(editor_request(server, uri, "completion", position: { line: 2, character: 29 }).map(&:label)).not_to include(":WORD")
      expect(editor_request(server, uri, "completion", position: { line: 3, character: 22 }).map(&:label)).not_to include(":WORD")
    end
    open_server(source.sub("logger.emit", "emit"), path: "ordinary.rb") do |server, uri|
      expect(editor_request(server, uri, "completion", position: { line: 2, character: 23 }).map(&:label)).not_to include(":WORD")
    end
  end

  it "offers literal token declarations and keeps ambiguous value arguments unchanged" do
    source = <<~RUBY
      class EditorLexer < Flexr::Lexer
        emits [:WORD, "WIDTH"]
        keywords %w[while], among: :WORD
        rule("a", emit: :WEIGHT)
        rule(/x/) { emit :W, text }
        rule(/y/) { emit :W, 123 }
      end
    RUBY

    open_server(source) do |server, uri|
      choices = editor_request(server, uri, "completion", position: { line: 4, character: 20 })
      expect(choices.map(&:label).grep(/\A:/)).to contain_exactly(":WEIGHT", ":WHILE", ":WIDTH", ":WORD")
      arguments = editor_request(server, uri, "completion", position: { line: 5, character: 25 })
      expect(arguments.map(&:label).grep(/\A:/)).to be_empty
    end
  end

  it "offers token names for a bare symbol in an incomplete shorthand rule" do
    source = "class EditorLexer < Flexr::Lexer\n  emits :WORD, :NUMBER\n  rule(/x/, emit: :)\nend\n"
    open_server(source) do |server, uri|
      result = editor_request(server, uri, "completion", position: { line: 2, character: 18 })
      expect(result.map(&:label)).to include(":WORD", ":NUMBER")
    end
  end

  it "limits completion in an unfinished action to the innermost lexer" do
    source = <<~RUBY
      class Outer < Flexr::Lexer
        emits :OTHER
        class Inner < Flexr::Lexer
          keywords({ "if" => :IF }, among: :WORD)
          rule(/x/) { emit : }
        end
      end
    RUBY
    open_server(source) do |server, uri|
      choices = editor_request(server, uri, "completion", position: { line: 4, character: 22 })
      expect(choices.map(&:label).grep(/\A:/)).to contain_exactly(":IF", ":WORD")
    end
  end

  it "outlines state blocks and rules in the current unsaved DSL tree" do
    source = <<~RUBY
      raise "specification code must never run"
      class EditorLexer < Flexr::Lexer
        rule(/a/, emit: :A)
        state :quoted do
          rule(/q/, emit: :Q)
          unrelated.rule(/ignored/)
        end
        def helper
          rule(/inside_method/)
        end
      end
    RUBY
    open_server(source) do |server, uri|
      symbols = JSON.parse(JSON.generate(editor_request(server, uri, "documentSymbol")))
      lexer = symbols.find { |symbol| symbol.fetch("name") == "EditorLexer" }
      children = lexer.fetch("children")
      expect(children.map { |symbol| symbol.fetch("name") }).to eq(["rule /a/", "state :quoted", "helper"])
      state = children.find { |symbol| symbol.fetch("name") == "state :quoted" }
      expect(state.fetch("selectionRange").fetch("start")).to eq("line" => 3, "character" => 8)
      expect(state.fetch("children").map { |child| child.fetch("name") }).to eq(["rule /q/"])
      server.process_message(method: "textDocument/didChange", params: {
        textDocument: { uri: uri, version: 2 },
        contentChanges: [{
          range: { start: { line: 3, character: 8 }, end: { line: 3, character: 15 } },
          text: ":replacement"
        }]
      })
      # The server reparses edited documents in its read loop before process_message.
      server.instance_variable_get(:@store).get(uri).parse!
      updated = JSON.parse(JSON.generate(editor_request(server, uri, "documentSymbol")))
      lexer = updated.find { |symbol| symbol.fetch("name") == "EditorLexer" }
      expect(lexer.fetch("children").map { |symbol| symbol.fetch("name") }).to include("state :replacement")
    end
    open_server(source, path: "ordinary.rb") do |server, uri|
      symbols = JSON.parse(JSON.generate(editor_request(server, uri, "documentSymbol")))
      lexer = symbols.find { |symbol| symbol.fetch("name") == "EditorLexer" }
      expect(lexer.fetch("children").map { |symbol| symbol.fetch("name") }).to eq(["helper"])
    end
  end

  it "is discovered and activated by Ruby LSP from the gem load path" do
    Dir.mktmpdir do |directory|
      script = File.join(directory, "discover.rb")
      File.write(script, <<~RUBY)
        require "ruby_lsp/internal"
        server = RubyLsp::Server.new(test_mode: true)
        server.load_addons
        puts JSON.generate(RubyLsp::Addon.addons.map { |addon| [addon.name, addon.error?] })
        server.run_shutdown
      RUBY
      # Keep the server's project discovery separate from the gem's load path.
      lib = File.expand_path("../lib", __dir__)
      output, errors, status = Open3.capture3(RbConfig.ruby, "-I", lib, script, chdir: directory)
      expect(status).to be_success, errors
      expect(JSON.parse(output)).to include(["flexr", false])
    end
  end
end
