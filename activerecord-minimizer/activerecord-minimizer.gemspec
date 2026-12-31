# frozen_string_literal: true

require_relative "lib/ar_minimizer/version"

Gem::Specification.new do |spec|
  spec.name = "activerecord-minimizer"
  spec.version = ArMinimizer::VERSION
  spec.authors = ["Sampo Kuokkanen"]
  spec.summary = "Only a reader and a writer per Active Record column, instead of ~20 methods"
  spec.license = "MIT"
  spec.description = "Generates only the reader and writer per Active Record column. Strict mode removes the other 19 attribute methods and names the replacement when one is called; otherwise each is generated the first time it is called."
  spec.homepage = "https://github.com/sampokuokkanen/rails-minify/tree/main/activerecord-minimizer"
  spec.metadata = {
    "source_code_uri" => "https://github.com/sampokuokkanen/rails-minify/tree/main/activerecord-minimizer",
    "changelog_uri" => "https://github.com/sampokuokkanen/rails-minify/blob/main/activerecord-minimizer/CHANGELOG.md",
    "bug_tracker_uri" => "https://github.com/sampokuokkanen/rails-minify/issues",
    "rubygems_mfa_required" => "true",
  }
  spec.required_ruby_version = ">= 3.4"
  spec.files = Dir["lib/**/*.rb", "README.md", "CHANGELOG.md", "LICENSE.txt"]

  spec.add_dependency "activerecord", ">= 8.0", "< 8.3"
end
