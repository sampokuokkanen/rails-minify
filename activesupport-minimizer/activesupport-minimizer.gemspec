# frozen_string_literal: true

require_relative "lib/as_minimizer/version"

Gem::Specification.new do |spec|
  spec.name = "activesupport-minimizer"
  spec.version = AsMinimizer::VERSION
  spec.authors = ["Sampo Kuokkanen"]
  spec.summary = "Checks for problems in Rails callbacks: missing targets, long chains, callbacks that save again"
  spec.license = "MIT"
  spec.description = "Finds callbacks (controllers, models, validations, jobs) naming methods that do not exist, chains with too many of the app's own callbacks, and model callbacks that save their own record."
  spec.homepage = "https://github.com/sampokuokkanen/rails-minify/tree/main/activesupport-minimizer"
  spec.metadata = {
    "source_code_uri" => "https://github.com/sampokuokkanen/rails-minify/tree/main/activesupport-minimizer",
    "changelog_uri" => "https://github.com/sampokuokkanen/rails-minify/blob/main/activesupport-minimizer/CHANGELOG.md",
    "bug_tracker_uri" => "https://github.com/sampokuokkanen/rails-minify/issues",
    "rubygems_mfa_required" => "true",
  }
  spec.required_ruby_version = ">= 3.4"
  spec.files = Dir["lib/**/*.rb", "README.md", "CHANGELOG.md", "LICENSE.txt"]

  spec.add_dependency "activesupport", ">= 8.0", "< 8.3"
end
