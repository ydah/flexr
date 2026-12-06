# frozen_string_literal: true

abort "flexr-native requires CRuby" unless RUBY_ENGINE == "ruby"

require "mkmf"

create_makefile("flexr_native_ext")
