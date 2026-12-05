# frozen_string_literal: true

Gem::Specification.new do |spec|
  spec.name = "flexr-native"
  spec.version = "0.1.0"
  spec.summary = "Optional CRuby DFA scanner for Flexr"
  spec.authors = ["Yudai Takada"]
  spec.license = "MIT"
  spec.homepage = "https://github.com/ydah/flexr"
  spec.metadata["source_code_uri"] = "https://github.com/ydah/flexr"
spec.metadata['rubygems_mfa_required'] = 'true'
  spec.required_ruby_version = ">= 3.4"
  spec.files = Dir["ext/**/*.{c,rb}", "lib/**/*.rb", "README.md", "LICENSE.txt"]
  spec.extensions = ["ext/flexr_native/extconf.rb"]
  spec.add_dependency "flexr", ">= 2.3", "< 4"
end
