# frozen_string_literal: true

require "coverage"
require "etc"
require "json"
require "rbconfig"
require "rspec/core"
require "tmpdir"

# Runs the suite in one process per CPU core. Every process loads all spec files
# and claims one top-level example group at a time, so there is no list of files.
module ParallelSpec
  class Worker < RSpec::Core::Runner
    def initialize(options, directory)
      super(options)
      @directory = directory
    end

    def run_specs(groups)
      loaded = @world.example_count(groups)
      reporter = @configuration.reporter
      passed = reporter.report(loaded) do
        @configuration.with_suite_hooks do
          groups.each_with_index.map { |group, index| !claim?(index) || group.run(reporter) }.all?
        end
      end
      report = { loaded: loaded, ran: reporter.examples.length, coverage: Coverage.running? ? Coverage.result : {} }
      File.write(File.join(@directory, "report-#{Process.pid}.json"), JSON.generate(report))
      exit_code(passed)
    end

    private

    def claim?(index)
      File.open(File.join(@directory, "group-#{index}"), File::WRONLY | File::CREAT | File::EXCL) { true }
    rescue Errno::EEXIST
      false
    end
  end

  module_function

  def run(*arguments, processes: Etc.nprocessors)
    Dir.mktmpdir("flexr-parallel-spec-") do |directory|
      command = [RbConfig.ruby, "-Ilib", __FILE__, directory, *arguments]
      statuses = Array.new(processes) { |number| Thread.new { stream(command, number) } }.map(&:value)
      reports = Dir[File.join(directory, "report-*.json")].map { |path| JSON.parse(File.read(path)) }
      ran = reports.sum { |report| report["ran"] }
      complete = ran.positive? && reports.length == processes && reports.all? { |report| report["loaded"] == ran }
      puts "#{ran} examples ran in #{processes} processes, #{complete ? 'each loaded example once' : 'INCOMPLETE'}"
      [statuses.all?(&:success?) && complete, reports]
    end
  end

  def stream(command, number)
    IO.popen(command, err: %i[child out]) do |output|
      output.each_line { |line| $stdout.write("[#{number}] #{line}") }
    end
    $? # rubocop:disable Style/SpecialGlobalVars
  end
end

if $PROGRAM_NAME == __FILE__
  directory, mode = ARGV
  Coverage.start(lines: true) if mode == "coverage"
  options = RSpec::Core::ConfigurationOptions.new(["spec"])
  exit ParallelSpec::Worker.new(options, directory).run($stderr, $stdout)
end
