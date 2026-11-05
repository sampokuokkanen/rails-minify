# frozen_string_literal: true

require "erb"
require "pathname"
require "shellwords"
require "yaml"

module RailsMinify
  # Production configuration that costs speed or memory, found by reading
  # the app's files and environment (bin/rails minify:doctor). It only
  # reports: nothing here fails a build.
  #
  # The environment is read from this process, config/deploy.yml (Kamal's
  # env.clear, top level and per role), the Dockerfile's ENV lines and
  # bin/docker-entrypoint's exports, since
  # doctor usually runs somewhere other than the server.
  class Doctor
    Finding = Data.define(:check, :found, :why, :fix) do
      def to_s = "#{found}\n   Why: #{why}\n   Fix: #{fix}"
    end

    CHECKS = %i[jit_before_boot jit_options falcon_preload puma_preload heap_warmup worker_count sentry_breadcrumbs load_async_executor].freeze
    ENV_KEYS = %w[RUBYOPT RUBY_YJIT_ENABLE RUBY_ZJIT_ENABLE WEB_CONCURRENCY].freeze

    # jit_at_boot: the JITs already on when rails-minify was required, before
    # Rails configured anything (RailsMinify.jit_at_boot).
    # gems: name => version of the bundled gems.
    # sentry_breadcrumbs: Sentry's configured breadcrumbs_logger, if Sentry is set up.
    # async_executor: ActiveRecord.async_query_executor (:global_thread_pool, ...); false when unknown.
    def initialize(root:, env: ENV, jit_at_boot: [], gems: {}, sentry_breadcrumbs: nil, async_executor: false)
      @root = Pathname(root)
      @env = env
      @jit_at_boot = jit_at_boot
      @gems = gems
      @sentry_breadcrumbs = sentry_breadcrumbs
      @async_executor = async_executor
    end

    def findings = CHECKS.flat_map { Array(send(it)) }

    def report(io = $stdout)
      found = findings
      io.puts "minify:doctor: #{CHECKS.size} checks, #{found.empty? ? "nothing found" : "#{found.size} found"}"
      found.each.with_index(1) { |finding, i| io.puts "\n#{i}. #{finding}" }
      found
    end

    # [label, {key => value}] for each place the environment is set.
    def env_sources
      @env_sources ||= [
        ["this process", @env.to_h.slice(*ENV_KEYS)],
        ["config/deploy.yml", deploy_env],
        ["Dockerfile", dockerfile_env],
        ["bin/docker-entrypoint", entrypoint_env],
      ].reject { |_, values| values.empty? }
    end

    private

    JIT_NAMES = { "yjit" => "YJIT", "zjit" => "ZJIT" }.freeze
    WHY_BOOT = "a JIT turned on at startup also compiles what only runs while booting " \
      "(RubyGems, requiring, eager loading). On Japan Voyage, ZJIT turned on after boot " \
      "compiled 12,612 → 9,557 methods and used about 25 MB less memory per process, at the same speed."

    def jit_before_boot
      found = env_sources.flat_map do |label, values|
        names = []
        names << "RUBY_YJIT_ENABLE=#{values["RUBY_YJIT_ENABLE"]}" if truthy?(values["RUBY_YJIT_ENABLE"])
        names << "RUBY_ZJIT_ENABLE=#{values["RUBY_ZJIT_ENABLE"]}" if truthy?(values["RUBY_ZJIT_ENABLE"])
        names += rubyopt(values).grep(/\A--(yjit|zjit|jit)\z/)
        names.map { "#{it} (#{label})" }
      end
      found += @jit_at_boot.map { "#{JIT_NAMES.fetch(it.to_s, it.to_s)} was already on when Rails loaded (this process)" }
      return if found.empty?

      Finding.new(:jit_before_boot, "JIT turned on before boot: #{found.join(", ")}", WHY_BOOT,
        "drop it and turn the JIT on after boot: config.yjit = true for YJIT, " \
        "config.zjit = true for ZJIT (Rails main).")
    end

    def jit_options
      env_sources.filter_map do |label, values|
        tokens = rubyopt(values)
        JIT_NAMES.filter_map do |jit, name|
          options = tokens.grep(/\A--#{jit}-/) - ["--#{jit}-disable"]
          next if options.empty? || tokens.include?("--#{jit}-disable") || tokens.include?("--#{jit}")

          Finding.new(:jit_options, "#{name} options without --#{jit}-disable: RUBYOPT=#{values["RUBYOPT"]} (#{label})",
            "any --#{jit}-* option turns #{name} on at startup, before boot. #{WHY_BOOT}",
            "put --#{jit}-disable before them (RUBYOPT=\"--#{jit}-disable #{options.join(" ")}\"); " \
            "they still apply when #{name} is turned on after boot.")
        end
      end.flatten
    end

    def falcon_preload
      return unless falcon_config && falcon_count != 1 && !falcon_config[/^\s*preload\b/]

      preload = %w[config/preload.rb preload.rb].find { @root.join(it).exist? }
      found = preload ? "#{preload} exists, but #{falcon_path} doesn't preload it" : "#{falcon_path} doesn't preload the app"
      Finding.new(:falcon_preload, found,
        "without preload every worker boots the app and holds its own copy; preloaded, the workers " \
        "share the parent's memory. On Japan Voyage, preloading with the heap warmed up, ZJIT " \
        "after boot and one query fix together took HTML p50 from 75 to 45 ms.",
        "add `preload \"config/preload.rb\"` to the service in #{falcon_path}, with that file requiring " \
        "config/environment and calling Process.warmup.")
    end

    def puma_preload
      config = read("config/puma.rb") or return
      return unless config[/^\s*workers\b/] && config[/^\s*preload_app!\s*\(?\s*false/]

      Finding.new(:puma_preload, "config/puma.rb has workers and preload_app! false",
        "every worker boots the app and holds its own copy instead of sharing the parent's.",
        "remove preload_app! false (Puma preloads by default with more than one worker).")
    end

    def heap_warmup
      return unless falcon_config
      return unless (version = @gems["async-service"]) && Gem::Version.new(version) <= Gem::Version.new("0.25.0")

      path = falcon_config[/^\s*preload\s*\(?\s*["']([^"']+)["']/, 1] or return
      script = read(path) or return
      return if script.include?("Process.warmup")

      Finding.new(:heap_warmup, "#{path} doesn't call Process.warmup (async-service #{version})",
        "async-service #{version} warms the heap up after forking the workers " \
        "(socketry/async-service#13), so each worker compacts its own copy and loses copy-on-write sharing.",
        "end #{path} with Process.warmup, after requiring config/environment.")
    end

    def worker_count
      return unless falcon_config && !falcon_config[/^\s*count\b/]

      set = env_sources.filter_map { |label, values| "WEB_CONCURRENCY=#{values["WEB_CONCURRENCY"]} (#{label})" if values["WEB_CONCURRENCY"] }
      return if set.empty?

      Finding.new(:worker_count, "#{falcon_path} sets no count, but #{set.join(", ")}",
        "Falcon doesn't read WEB_CONCURRENCY: it starts one worker per CPU.",
        "add `count ENV.fetch(\"WEB_CONCURRENCY\", Etc.nprocessors).to_i` to the service.")
    end

    def sentry_breadcrumbs
      loggers = Array(@sentry_breadcrumbs).map(&:to_sym)
      configured = loggers.include?(:active_support_logger) ? "config.breadcrumbs_logger" : nil
      configured ||= Dir[@root.join("config/initializers/*.rb").to_s].sort.find do |file|
        File.read(file).match?(/breadcrumbs_logger\s*=.*[:"']active_support_logger\b/)
      end&.then { Pathname(it).relative_path_from(@root).to_s }
      return unless configured

      Finding.new(:sentry_breadcrumbs, "Sentry breadcrumbs_logger includes :active_support_logger (#{configured})",
        "it subscribes to every notification (each SQL query, render, instantiation) and reads the clock " \
        "twice per event, whether Sentry is sending anything or not.",
        "use :monotonic_active_support_logger (no clock calls), or drop it if you don't read those breadcrumbs.")
    end

    def load_async_executor
      return unless @async_executor.nil?

      file = Dir[@root.join("app/**/*.rb").to_s].sort.find { File.read(it).include?("load_async") } or return
      Finding.new(:load_async_executor, "#{Pathname(file).relative_path_from(@root)} calls load_async, " \
        "but config.active_record.async_query_executor isn't set",
        "without an executor load_async runs the query in the foreground, where it is, as if it weren't there.",
        "set config.active_record.async_query_executor = :global_thread_pool, and make the database pool " \
        "big enough for the requests plus global_executor_concurrency (default 4).")
    end

    def falcon_path = %w[falcon.rb config/falcon.rb].find { @root.join(it).exist? }
    def falcon_config = (@falcon_config ||= [falcon_path && read(falcon_path)]).first

    # nil when it can't be told from the file.
    def falcon_count
      value = falcon_config[/^\s*count\s*\(?\s*(\d+)\s*\)?\s*$/, 1]
      value&.to_i
    end

    def read(path)
      file = @root.join(path)
      file.read if file.file?
    end

    def rubyopt(values) = values["RUBYOPT"].to_s.split
    def truthy?(value) = value && !%w[0 false no].include?(value.to_s.strip.downcase) && !value.to_s.strip.empty?

    def deploy_env
      text = read("config/deploy.yml") or return {}
      config = YAML.safe_load(ERB.new(text).result, aliases: true)
      return {} unless config.is_a?(Hash)

      roles = config["servers"].is_a?(Hash) ? config["servers"].values.grep(Hash) : []
      [config, *roles].each_with_object({}) do |section, env|
        clear = section.dig("env", "clear") if section["env"].is_a?(Hash)
        env.merge!(clear.transform_values(&:to_s).slice(*ENV_KEYS)) if clear.is_a?(Hash)
      end
    rescue StandardError, SyntaxError
      {}
    end

    def entrypoint_env
      text = read("bin/docker-entrypoint") or return {}
      text.scan(/^\s*export\s+(\w+)=(.*)$/).each_with_object({}) do |(key, value), env|
        env[key] = (Shellwords.split(value).first.to_s rescue value) if ENV_KEYS.include?(key)
      end
    end

    def dockerfile_env
      text = read("Dockerfile") or return {}
      text.gsub(/\\\r?\n/, " ").lines.each_with_object({}) do |line, env|
        next unless (args = line[/\A\s*ENV\s+(.*)/i, 1])

        words = Shellwords.split(args) rescue next
        if words.first&.include?("=")
          words.each { |word| key, value = word.split("=", 2); env[key] = value.to_s if ENV_KEYS.include?(key) }
        elsif ENV_KEYS.include?(words.first)
          env[words.first] = words.drop(1).join(" ")
        end
      end
    end
  end
end
