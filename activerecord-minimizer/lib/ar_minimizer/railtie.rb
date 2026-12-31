# frozen_string_literal: true

module ArMinimizer
  class Railtie < Rails::Railtie
    config.ar_minimizer = ActiveSupport::OrderedOptions.new

    # In config/application.rb:
    #
    #   config.ar_minimizer.slim = true       # generate only readers and writers
    #   config.ar_minimizer.strict = false    # ... and generate the rest when first called, instead of removing them
    #
    # config/ar_minimizer_keep.txt, if present, lists methods to generate at
    # boot (one "name" or "Model#name" per line; see ar_minimizer:profile).
    initializer "ar_minimizer", before: :load_config_initializers do |app|
      options = app.config.ar_minimizer
      Railtie.warn_removed(options)
      keep_file = app.root.join("config/ar_minimizer_keep.txt")

      ActiveSupport.on_load(:active_record) do
        if options.slim
          keep_methods = keep_file.exist? ? ArMinimizer::Slim.parse_keep_file(keep_file.read) : []
          ArMinimizer::Slim.enable!(keep_methods: keep_methods, strict: options.strict != false)
        end
        ArMinimizer::Profile.start!(ENV["AR_MINIMIZER_PROFILE"]) if ENV["AR_MINIMIZER_PROFILE"]
      end
    end

    REMOVED = %i[views load_time small_records guards].freeze

    # Options earlier versions read; turning one on now would quietly do nothing.
    def self.warn_removed(options, out: $stderr)
      REMOVED.each do |name|
        out.puts "activerecord-minimizer: config.ar_minimizer.#{name} was removed (it made nothing faster in production); delete the setting." if options[name].present?
      end
    end

    rake_tasks do
      namespace :ar_minimizer do
        desc "Write config/ar_minimizer.json from the loaded models (commit it, like db/schema.rb)"
        task manifest: :environment do
          Rails.application.eager_load!
          path = Rails.root.join("config/ar_minimizer.json")
          index = ArMinimizer::Index.from_models
          # Models whose tables can't be read are left out: with none readable
          # (no database set up yet), the manifest would describe no models.
          if ActiveRecord::Base.descendants.any? { !it.abstract_class? } &&
              ActiveRecord::Base.descendants.none? { !it.abstract_class? && ArMinimizer::Index.table?(it) }
            abort "ar_minimizer: no model's table exists in the #{Rails.env} database; set it up (bin/rails db:prepare) first"
          end
          File.write(path, ArMinimizer::Manifest.dump(index))
          puts "ar_minimizer: #{path.relative_path_from(Rails.root)} (#{index.size} methods, #{ArMinimizer::Manifest.digest(index)})"
        end

        namespace :manifest do
          desc "Fail if config/ar_minimizer.json doesn't match the models (for CI)"
          task check: :environment do
            Rails.application.eager_load!
            path = Rails.root.join("config/ar_minimizer.json")
            abort "ar_minimizer: #{path} is missing or out of date; run bin/rails ar_minimizer:manifest" unless ArMinimizer::Manifest.state(path) == "up to date"
            puts "ar_minimizer: manifest up to date"
          end
        end

        desc "Print slow-path calls recorded with AR_MINIMIZER_PROFILE=dir, as a keep list " \
          "(DIR=tmp/ar_minimizer, MIN=1)"
        task :profile do
          min = Integer(ENV.fetch("MIN", "1"))
          ArMinimizer::Profile.report(ENV.fetch("DIR", "tmp/ar_minimizer")).each do |name, n|
            puts "#{name} # #{n} calls" if n >= min
          end
        end
      end
    end
  end
end
