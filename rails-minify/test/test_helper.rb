# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "minitest/autorun"
require "rails"
require "active_record/railtie"
require "rails_minify"

class TestApp < Rails::Application
  config.root = File.expand_path("..", __dir__)
  config.eager_load = false
  config.logger = Logger.new(nil)
  config.secret_key_base = "x" * 64
end
ENV["DATABASE_URL"] = "sqlite3::memory:"
Rails.application.initialize!
