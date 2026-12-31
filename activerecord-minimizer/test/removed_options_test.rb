# frozen_string_literal: true

require "test_helper"
require "rails"
require "ar_minimizer/railtie"

class RemovedOptionsTest < Minitest::Test
  def warnings(**options)
    out = StringIO.new
    ArMinimizer::Railtie.warn_removed(ActiveSupport::OrderedOptions.new.merge!(options), out: out)
    out.string
  end

  def test_says_when_a_removed_option_is_on
    assert_includes warnings(small_records: true), "config.ar_minimizer.small_records was removed"
    assert_empty warnings(slim: true, strict: false, views: false)
  end
end
