# frozen_string_literal: true

require "erb"
require "fileutils"
require "rdoc"
require "rdoc/markdown"
require "tmpdir"
require_relative "../../lib/flexr/version"

class Manual < RDoc::Markup::ToHtml
  Section = Data.define(:id, :text, :number, :children)

  def initialize
    super(RDoc::Options.new)
    @chapters = []
  end

  def accept_heading(heading)
    text = to_html(heading.text)
    if heading.level == 1
      @title = text
      return
    end

    case heading.level
    when 2
      items = @chapters
      number = (items.size + 1).to_s
    when 3
      items = @chapters.last.children
      number = "#{@chapters.size}.#{items.size + 1}"
    else
      return super
    end
    section = Section.new(heading.label, text, number, [])
    items << section
    tag = "h#{heading.level}"
    @res << %(<#{tag} id="#{section.id}">#{link(section)}</#{tag}>)
  end

  def link(section)
    %(<a href="##{section.id}"><span class="secno">#{section.number}</span>#{section.text}</a>)
  end

  def render
    @body = RDoc::Markdown.parse(File.read("doc/manual/manual.md")).accept(self)
    ERB.new(File.read("doc/manual/template.html.erb"), trim_mode: "-").result(binding)
  end
end

Dir.chdir(File.expand_path("../..", __dir__)) do
  Dir.mktmpdir("flexr-rdoc") do |tmp|
    output = File.join(tmp, "html")
    RDoc::RDoc.new.document(["--quiet", "--op", output, "--title", "Flexr Documentation",
                             "--page-dir", "doc", "--main", "Index.md", "--exclude", "doc/manual/",
                             "lib/flexr/lexer.rb", "lib/flexr/dsl.rb", "lib/flexr/runtime/core.rb"])
    File.write(File.join(output, "manual.html"), Manual.new.render)
    # Keep links inside the current preview as well as on GitHub Pages.
    Dir[File.join(output, "*.html")].each do |page|
      File.write(page, File.read(page).gsub('href="https://ydah.github.io/flexr/', 'href="./'))
    end
    # The dev server resolves the root through Astro's router.
    FileUtils.mkdir_p("site/.astro")
    FileUtils.mv(File.join(output, "index.html"), "site/.astro/rdoc-index.html")
    FileUtils.mkdir_p("site/public")
    FileUtils.cp_r(Dir[File.join(output, "*")].reject { |path| path.end_with?(".rid") }, "site/public")
  end
end
