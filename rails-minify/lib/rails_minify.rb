# frozen_string_literal: true

require "rails_minify/version"
require "as_minimizer"
require "ar_minimizer"

# Strict mode, in every environment, so a call to a removed method fails in CI:
#
#   config.ar_minimizer.slim = true   # only readers and writers per column
#
# ZJIT after boot is Rails' own config.zjit (Rails main).
module RailsMinify
  autoload :AB, "rails_minify/ab"
  autoload :AsyncQueries, "rails_minify/async_queries"
  autoload :Doctor, "rails_minify/doctor"
  autoload :SqlProfile, "rails_minify/sql_profile"

  # The JITs already on when this file is required (Bundler.require, before
  # Rails configures anything): turned on from the command line or the
  # environment, so they compile boot too. minify:doctor reports them.
  JIT_AT_BOOT = %i[yjit zjit].select do |jit|
    defined?(RubyVM) && RubyVM.const_defined?(jit.upcase) && RubyVM.const_get(jit.upcase).enabled?
  end.freeze
end

require "rails_minify/railtie" if defined?(Rails::Railtie)
