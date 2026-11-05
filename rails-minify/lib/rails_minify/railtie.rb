# frozen_string_literal: true

module RailsMinify
  class Railtie < Rails::Railtie
    config.rails_minify = ActiveSupport::OrderedOptions.new

    # After config/environments/*.rb, before any initializer reads the
    # minimizers' options.
    config.before_initialize do |app|
      Railtie.apply_ab(app.config)
      Railtie.warn_removed(app.config)
    end

    # In an A/B run (rails-minify-ab), group B gets config.rails_minify.ab
    # (called with the app's config) and both groups a log tag, after the
    # request id, which minify:ab:report reads.
    def self.apply_ab(config, group: AB.group)
      return unless group

      config.rails_minify.ab&.call(config) if group == "B"
      tags = Array(config.log_tags)
      tags = [:request_id, *tags] unless tags.include?(:request_id)
      config.log_tags = [*tags, AB.log_tag(group)]
    end

    REMOVED = {
      enabled: "set config.ar_minimizer.slim = true for strict mode, and Rails' config.zjit = true for ZJIT",
      zjit: "use Rails' config.zjit = true (Rails main), which turns ZJIT on after boot the same way",
    }.freeze

    # Options earlier versions read; setting one now would quietly do nothing.
    def self.warn_removed(config, out: $stderr)
      REMOVED.each do |name, instead|
        out.puts "rails-minify: config.rails_minify.#{name} was removed; #{instead}." unless config.rails_minify[name].nil?
      end
    end

    PATCHES = {
      action_text_plain_text: ["ActionText::Content", :action_text_content, -> { Patches::ActionTextPlainText.install! }],
      omniauth: ["OmniAuth::Strategy", nil, -> { Patches::OmniAuthPassthrough.install! }],
      request_host: ["ActionDispatch::Request", nil, -> { Patches::RequestHost.install! }],
    }.freeze

    initializer "rails_minify.patches" do |app|
      patches = app.config.rails_minify.patches
      next unless patches

      (patches == true ? PATCHES.keys : Array(patches)).each do |name|
        constant, hook, install = PATCHES.fetch(name.to_sym)
        if hook
          ActiveSupport.on_load(hook) { install.call }
        else
          config.after_initialize { install.call if Object.const_defined?(constant) }
        end
      end
    end

    # Sampled: which relations the views load that load_async could start
    # in the controller (RailsMinify::AsyncQueries).
    initializer "rails_minify.async_queries" do |app|
      rate = app.config.rails_minify.async_queries
      AsyncQueries.install!(rate: rate) if rate
    end

    # Sampled: each query's time, rows and call site (RailsMinify::SqlProfile).
    initializer "rails_minify.sql_profile" do |app|
      rate = app.config.rails_minify.sql_profile
      SqlProfile.install!(rate: rate) if rate
    end

    rake_tasks do
      namespace :minify do
        prepare = lambda do
          app = Rails.application
          app.eager_load!
          # Routes define methods too (Devise's authenticate_user!); Rails 8 loads them lazily.
          app.respond_to?(:reload_routes_unless_loaded) ? app.reload_routes_unless_loaded : app.reload_routes!
          app
        end

        desc "How much of the app runs compiled, and why the rest doesn't (VERBOSE=1 for every item)"
        task census: :environment do
          app = prepare.call
          verbose = ENV["VERBOSE"] == "1"
          routed = AsMinimizer::Check.routed_actions(app.routes)
          sections = {
            "Active Record (activerecord-minimizer)" => ArMinimizer::Census.report(root: app.root),
            "Callbacks (activesupport-minimizer)" => AsMinimizer::Census.report(routed: routed),
          }
          if defined?(ApMinimizer::Census)
            sections["Routes and views (actionpack-minimizer)"] = ApMinimizer::Census.report(app.routes, app.paths["app/views"].existent)
          end
          sections.each do |title, result|
            puts title
            result.lines(verbose: verbose).each { puts "  #{it}" }
            puts
          end
        end

        namespace :ab do
          desc "Compare groups A and B in a request log from an A/B run (LOG=file, - for stdin; ACTIONS=10)"
          task :report do
            path = ENV.fetch("LOG") { abort "LOG=path/to/log (or LOG=- for stdin)" }
            lines = path == "-" ? $stdin.each_line : File.foreach(path)
            RailsMinify::AB::Report.new(lines).report(actions: Integer(ENV.fetch("ACTIONS", "10")))
          end

          desc "Memory (RSS, PSS) of each A/B group's processes, from /proc; run where the server runs"
          task :memory do
            RailsMinify::AB::Memory.report
          end
        end

        namespace :sql do
          desc "Queries ranked by total time, from a log with config.rails_minify.sql_profile set " \
               "(LOG=file, - for stdin; QUERIES=20, ACTIONS=10; EXPLAIN=1 adds SQLite query plans)"
          task :report do
            path = ENV.fetch("LOG") { abort "LOG=path/to/log (or LOG=- for stdin)" }
            explain = nil
            if ENV["EXPLAIN"] == "1"
              Rake::Task[:environment].invoke
              explain = RailsMinify::SqlProfile::Report.sqlite_explainer
            end
            lines = path == "-" ? $stdin.each_line : File.foreach(path)
            RailsMinify::SqlProfile::Report.new(lines).report(queries: Integer(ENV.fetch("QUERIES", "20")),
              actions: Integer(ENV.fetch("ACTIONS", "10")), explain: explain)
          end
        end

        namespace :async do
          desc "Relations the views load that load_async could start in the controller, from a log with " \
               "config.rails_minify.async_queries set (LOG=file, - for stdin; ACTIONS=10)"
          task :report do
            path = ENV.fetch("LOG") { abort "LOG=path/to/log (or LOG=- for stdin)" }
            lines = path == "-" ? $stdin.each_line : File.foreach(path)
            RailsMinify::AsyncQueries::Report.new(lines).report(actions: Integer(ENV.fetch("ACTIONS", "10")))
          end
        end

        desc "Report production configuration that costs speed or memory (JIT before boot, " \
             "no preload, heap warmed up after the fork, ...); never fails"
        task doctor: :environment do
          app = Rails.application
          sentry = Sentry.configuration&.breadcrumbs_logger if defined?(Sentry) && Sentry.respond_to?(:initialized?) && Sentry.initialized?
          RailsMinify::Doctor.new(root: app.root, jit_at_boot: RailsMinify::JIT_AT_BOOT,
            gems: Gem.loaded_specs.transform_values { it.version.to_s }, sentry_breadcrumbs: sentry,
            async_executor: (ActiveRecord.async_query_executor if defined?(ActiveRecord))).report
        end

        desc "Fail on callback problems (missing targets, chains longer than callback_limit, " \
             "callbacks that save their own record) and an out-of-date manifest"
        task check: :environment do
          app = prepare.call
          options = app.config.rails_minify
          routed = AsMinimizer::Check.routed_actions(app.routes)
          failed = false
          report = lambda do |title, items, mode|
            next puts("#{title}: none") if items.empty?

            puts "#{title}: #{items.size}#{" (warning)" if mode == :warn}"
            items.each { puts "  #{it}" }
            failed ||= mode != :warn
          end

          missing = AsMinimizer::Check.callback_targets(routed: routed).select { it.status == :missing }
          report.("callback targets naming no method", missing, :fail)

          limit = options.callback_limit || 5
          report.("callback chains with more than #{limit} of the app's callbacks",
            AsMinimizer::Check.long_chains(limit: limit, root: app.root.to_s, routed: routed,
              exclude: options.callback_limit_exclude.nil? ? ["ApplicationController"] : Array(options.callback_limit_exclude)),
            (options.callback_limit_mode || :fail).to_sym)

          report.("callbacks saving their own record",
            AsMinimizer::Check.callback_loops(root: app.root.to_s, allow: Array(options.allow_callback_loops)), (options.callback_loops || :fail).to_sym)

          if defined?(ArMinimizer::Census) && app.root.join("config/ar_minimizer.json").exist?
            manifest = ArMinimizer::Census.manifest_state(app.root, ArMinimizer::Index.from_models)
            puts "manifest: #{manifest}"
            failed ||= manifest.start_with?("out of date")
          end
          abort if failed
        end
      end
    end
  end
end
