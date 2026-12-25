# frozen_string_literal: true

require "erb"
require "fileutils"
require "json"
require "rdoc"
require "rdoc/markdown"
require "tmpdir"
require "yaml"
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
    %(<a href="##{section.id}"><span class="secno">#{section.number}</span> #{section.text}</a>)
  end

  def render
    @body = RDoc::Markdown.parse(File.read("doc/manual/manual.md")).accept(self)
    ERB.new(File.read("doc/manual/template.html.erb"), trim_mode: "-").result(binding)
  end
end

# RDoc supplies the same navigation, search and theme controls to every page.
LINKS = {
  "" => "Documentation index",
  "learn/getting-started/" => "Getting started",
  "manual.html" => "Reference manual",
  "docs/" => "Guides and reference",
  "Flexr.html" => "Ruby API",
  "examples/" => "Examples",
  "playground/" => "Playground",
  "development/" => "Development"
}.freeze

def guides(prefix = "")
  root = "site/src/content/docs"
  Dir.glob(["#{prefix}{learn,reference,concepts}/*.md", "#{prefix}benchmarks.md"], base: root).to_h do |source|
    metadata = YAML.safe_load_file(File.join(root, source))
    ["#{source.delete_suffix('.md')}/", metadata.fetch("title")]
  end
end

def navigation(current, prefix = "")
  links = LINKS.transform_keys { |path| %w[learn/getting-started/ examples/].include?(path) ? prefix + path : path }
  pages = guides(prefix).except(*links.keys)
  groups = %w[Learn Concepts Reference Project].to_h do |group|
    folder = group == "Project" ? "benchmarks/" : "#{group.downcase}/"
    [group, pages.select { |path, _| path.start_with?(prefix + folder) }]
  end
  template = ERB.new(File.read("site/scripts/navigation.html.erb"), trim_mode: "-")
  template.result_with_hash(links: links, current: current, groups: groups)
end

def search_pages
  pages = LINKS.merge(guides).merge(guides("stable/").transform_values { |title| "#{title} (stable)" })
  Dir["docs/**/*.md", "CONTRIBUTING.md", "doc/development/*.md"].each do |source|
    path = if source.start_with?("doc/")
             source.delete_prefix("doc/").sub(/\.md$/, "_md.html")
           else
             source.sub(%r{(/README)?\.md$}, "/").downcase
           end
    pages[path] = File.foreach(source).find { |line| line.start_with?("# ") }.delete_prefix("# ").strip
  end
  pages.map { |path, title| { name: title, full_name: title, type: "page", path: path } }
end

def with_navigation(html, current, prefix = "")
  # Replace Aliki's file list only. API pages also have class and method lists.
  pages = %r{<div id="fileindex-section".*?</div>}m
  raise "Missing RDoc page list in #{current}" unless html.match?(pages)

  html.sub(pages) { navigation(current, prefix) }
      .sub('<header class="top-navbar">', '<a class="skip-link" href="#main-content">Skip to content</a>\\0')
      .sub('<main role="main"', '<main role="main" id="main-content"')
      .sub("Search (/) for a class, method...", "Search (/) for a page, class or method")
      .sub(/href="([^"]*)rdoc.css[^"]*"\s+rel="stylesheet"\s*>/, '\0<link rel="stylesheet" href="\1docs.css">')
      .sub('id="navigation"', 'id="navigation" aria-label="Main"')
      .gsub('href="https://ydah.github.io/flexr/', 'href="/flexr/')
end

Dir.chdir(File.expand_path("../..", __dir__)) do
  Dir.mktmpdir("flexr-rdoc") do |tmp|
    output = File.join(tmp, "html")
    RDoc::RDoc.new.document(["--quiet", "--op", output, "--title", "Flexr Documentation",
                             "--page-dir", "doc", "--main", "Index.md", "--exclude", "doc/manual/",
                             "lib/flexr/lexer.rb", "lib/flexr/dsl.rb", "lib/flexr/runtime/core.rb"])
    FileUtils.cp("site/src/styles/docs.css", File.join(output, "css"))
    index = File.read(File.join(output, "index.html"))
    manual = index.sub("<title>Flexr Documentation</title>", "<title>Flexr Reference Manual</title>")
                  .sub(%r{<main role="main">.*?</main>}m) { %(<main role="main">#{Manual.new.render}</main>) }
    File.write(File.join(output, "manual.html"), manual)

    Dir.glob("**/*.html", base: output).each do |name|
      page = File.join(output, name)
      current = name == "index.html" ? "" : name
      File.write(page, with_navigation(File.read(page), current))
    end

    FileUtils.mkdir_p("site/.astro")
    File.write("site/.astro/rdoc-stable.html", with_navigation(index, nil, "stable/"))
    FileUtils.mv(File.join(output, "index.html"), "site/.astro/rdoc-index.html")
    FileUtils.mkdir_p("site/public")
    FileUtils.cp_r(Dir[File.join(output, "*")].reject { |path| path.end_with?(".rid") }, "site/public")
    File.open("site/public/js/search_data.js", "a") do |js|
      js.puts "search_data.index.push(...#{JSON.generate(search_pages)});"
      js.puts 'var index_rel_prefix = "/flexr/";'
    end
  end
end
