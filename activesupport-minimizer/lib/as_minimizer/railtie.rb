# frozen_string_literal: true

module AsMinimizer
  class Railtie < Rails::Railtie
    config.as_minimizer = ActiveSupport::OrderedOptions.new

    initializer "as_minimizer" do |app|
      next unless app.config.as_minimizer.unroll_callbacks

      $stderr.puts "activesupport-minimizer: config.as_minimizer.unroll_callbacks was removed (it made nothing faster in production); delete the setting."
    end

    rake_tasks do
      namespace :as_minimizer do
        desc "List callbacks (before_action, before_save, ...) naming methods that don't exist; fails if any"
        task check: :environment do
          Rails.application.eager_load!
          # Routes define methods too (Devise's authenticate_user!); Rails 8 loads them lazily.
          app = Rails.application
          app.respond_to?(:reload_routes_unless_loaded) ? app.reload_routes_unless_loaded : app.reload_routes!
          problems = AsMinimizer::Check.callback_targets(routed: AsMinimizer::Check.routed_actions(app.routes))
          problems.each { puts "  #{it}" }
          missing = problems.count { it.status == :missing }
          puts "as_minimizer: #{missing} missing, #{problems.size - missing} possibly answered by method_missing"
          abort if missing.positive?
        end
      end
    end
  end
end
