# Releasing

Run these checks from a clean checkout on the target Ruby versions before
pushing a release tag:

```sh
bundle exec rake test
BUNDLE_GEMFILE=gemfiles/tools.gemfile bundle install
BUNDLE_GEMFILE=gemfiles/tools.gemfile bundle exec rubocop
bundle exec rake docs:verify
bundle exec rake modes:equivalence golden:verify accel:equivalence dogfood:verify
bundle exec rake generated:verify unicode:verify examples:check
bundle exec rake test:differential test:random_rules fuzz
bundle exec rake bench:regression
```

Build the native extension and run its tests. They also check the Flexr
versions that `native/flexr-native.gemspec` accepts, which a major version
must update:

```sh
mkdir -p tmp/native-build
(cd tmp/native-build && ruby ../../native/ext/flexr_native/extconf.rb && make)
bundle exec ruby -Ilib -Inative/lib -Itmp/native-build -e 'Dir["native/test/*_test.rb"].sort.each { |path| require_relative path }'
RUBYLIB="$PWD/lib:$PWD/native/lib:$PWD/tmp/native-build" bundle exec rspec spec/certificate_native_spec.rb
```

`dot:verify` is required when Graphviz is available. It parses the generated DOT
output as SVG and should be run before a release that changes CLI visualization.

Then:

1. Review the commits since the previous release, add a dated version section
   to [the changelog](../CHANGELOG.md), and update `lib/flexr/version.rb`.
   Describe only changes users can observe or need to act on. Omit
   documentation-only changes and internal work with no user-visible effect.
   Link to `blob/vX.Y.Z/docs/...` URLs, because the section becomes the GitHub
   Release. Regenerate `lib/flexr/regexp/tokenizer.rb` and
   `spec/fixtures/generated.rb`, which record the version. For a major version,
   also update the Flexr requirement in `lib/flexr/project_templates/*/Gemfile`
   and `native/flexr-native.gemspec`, and the version in `native/README.md`.
2. Verify the gemspec metadata URLs.
3. Build and inspect the package with `gem build flexr.gemspec`.
4. Confirm generated golden files and the Unicode snapshot are intentional.
5. Create the release tag only after the working tree and CI are clean.

Pushing a tag such as `v2.1.0` starts the release workflow. The tag must match
`lib/flexr/version.rb` and have a corresponding numbered changelog section.
The workflow runs the checks on Ruby 3.4 and 4.0, publishes the gem with
RubyGems Trusted Publishing, then creates the GitHub Release from that
changelog section. Prerelease tags create GitHub prereleases.

The hosted benchmark uses the portable gate because shared runner speed
varies. Run the local benchmark command above on the reference machine to
check the absolute throughput floor before publishing. If the GitHub Release
step fails after the gem is published, rerun the failed jobs.

Unicode snapshot changes are minor-version compatibility changes because they
can change generated output. Stable runtime and generated-file contracts are
preserved within a major version unless this document and the changelog
state a migration.
