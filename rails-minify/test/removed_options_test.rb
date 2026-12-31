# frozen_string_literal: true

require "test_helper"

class RemovedOptionsTest < Minitest::Test
  def warnings(**rails_minify)
    config = Struct.new(:rails_minify).new(ActiveSupport::OrderedOptions.new.merge!(rails_minify))
    out = StringIO.new
    RailsMinify::Railtie.warn_removed(config, out: out)
    out.string
  end

  def test_says_what_to_set_instead
    assert_includes warnings(enabled: true), "config.rails_minify.enabled was removed; set config.ar_minimizer.slim = true"
    assert_includes warnings(zjit: false), "config.rails_minify.zjit was removed; use Rails' config.zjit = true"
    assert_includes warnings(patches: true), "config.rails_minify.patches was removed"
  end

  def test_quiet_when_neither_is_set
    assert_empty warnings(sql_profile: 0.01)
    assert_empty warnings(patches: [])
  end
end
