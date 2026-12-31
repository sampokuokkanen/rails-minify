# frozen_string_literal: true

require "active_support"
require "active_support/callbacks"
require "as_minimizer/version"

module AsMinimizer
  autoload :Check, "as_minimizer/check"
end

require "as_minimizer/railtie" if defined?(Rails::Railtie)
