# frozen_string_literal: true

require "active_support"
require "active_support/lazy_load_hooks"
require "ar_minimizer/version"

# ActiveRecord defines, for every column, a reader, a writer and one method per
# attribute method pattern: name?, name_changed?, name_was, saved_change_to_name?,
# name_before_type_cast, restore_name!, ... (22 patterns in Rails 8.1).
#
# ArMinimizer::Slim stops generating everything except the readers and writers.
module ArMinimizer
  autoload :Slim, "ar_minimizer/slim"
  autoload :Index, "ar_minimizer/index"
  autoload :Manifest, "ar_minimizer/manifest"
  autoload :Profile, "ar_minimizer/profile"
end

ActiveSupport.on_load(:active_record) do
  singleton_class.prepend ArMinimizer::Slim
  prepend ArMinimizer::Slim::Record
end

require "ar_minimizer/railtie" if defined?(Rails::Railtie)
