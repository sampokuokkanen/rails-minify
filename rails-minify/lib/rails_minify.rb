# frozen_string_literal: true

require "rails_minify/version"
require "as_minimizer"
require "ar_minimizer"
begin
  require "ap_minimizer" # optional: gem "actionpack-minimizer"
rescue LoadError => e
  raise unless e.path == "ap_minimizer"
end

# Strict mode, in every environment, so a call to a removed method fails in CI:
#
#   config.ar_minimizer.slim = true   # only readers and writers per column
#
# ZJIT after boot is Rails' own config.zjit (Rails main).
#
# Experimental, each off unless set: the other minimizer options
# (ar_minimizer.views, .load_time, .small_records, as_minimizer.unroll_callbacks,
# ap_minimizer.*) and the patches for parts of Rails and common gems that redo
# work on every request (config.rails_minify.patches = true, or a list):
#   :action_text_plain_text  ActionText::Content#to_plain_text, once per distinct HTML
#   :omniauth                OmniAuth strategies skip their per-request dup off their paths
#   :request_host            ActionDispatch::Request#host without a substitution per call
module RailsMinify
  autoload :AB, "rails_minify/ab"
  autoload :AsyncQueries, "rails_minify/async_queries"
  autoload :Doctor, "rails_minify/doctor"
  autoload :SqlProfile, "rails_minify/sql_profile"

  # The JITs already on when this file is required (Bundler.require, before
  # Rails configures anything): turned on from the command line or the
  # environment, so they compile boot too. minify:doctor reports them.
  JIT_AT_BOOT = %i[yjit zjit].select { |jit| RubyVM.const_defined?(jit.upcase) && RubyVM.const_get(jit.upcase).enabled? }.freeze

  module Patches
    autoload :ActionTextPlainText, "rails_minify/patches/action_text_plain_text"
    autoload :OmniAuthPassthrough, "rails_minify/patches/omniauth_passthrough"
    autoload :RequestHost, "rails_minify/patches/request_host"
  end
end

require "rails_minify/railtie" if defined?(Rails::Railtie)
