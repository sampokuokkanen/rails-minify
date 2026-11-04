# frozen_string_literal: true

module RailsMinify
  # Finds queries a page could run with load_async, from production traffic
  # (config.rails_minify.async_queries = 0.01 samples 1% of requests).
  #
  # When a controller renders, every relation it left in an instance variable
  # unloaded already has its SQL fixed: nothing the view does can change it.
  # So all of them can start at once, in the background, while the view
  # renders, instead of one after another where the view first uses each.
  # For each sampled request that has such relations, one log line records
  # which the view loaded, the time its main query took and when the view
  # first needed it; bin/rails minify:async:report LOG=... adds the lines up
  # and estimates what load_async would save per action.
  #
  # Only main queries move to the background: a relation's preloads
  # (includes/preload) still run in the foreground when it's used, so they
  # aren't counted. Relations the view counts (size, any?) without loading
  # aren't candidates. Association proxies (@user.posts) aren't either.
  module AsyncQueries
    TAG = "[rails-minify] load_async"

    class << self
      attr_reader :rate, :logger

      # rate: true or 1.0 for every request, a Float for a share of them,
      # nil/false to stop.
      def install!(rate:, logger: nil)
        @rate = rate == true ? 1.0 : rate
        @logger = logger
        return if @installed

        @installed = true
        ActiveSupport.on_load(:action_controller_base) { prepend ControllerHook }
        ActiveSupport.on_load(:active_record) { ActiveRecord::Relation.prepend RelationHook }
        ActiveSupport::Notifications.monotonic_subscribe("sql.active_record") do |_, start, finish, _, payload|
          current&.sql((finish - start) * 1000.0, payload)
        end
      end

      def current = ActiveSupport::IsolatedExecutionState[:rails_minify_async_queries]

      def sample? = rate && (rate >= 1.0 || rand < rate)

      def track(action)
        request = Request.new(action)
        ActiveSupport::IsolatedExecutionState[:rails_minify_async_queries] = request
        yield
      ensure
        ActiveSupport::IsolatedExecutionState[:rails_minify_async_queries] = nil
        line = request&.log_line
        (logger || ActiveRecord::Base.logger)&.info(line) if line
      end
    end

    Candidate = Struct.new(:name, :relation, :model, :query_ms, :offset_ms)

    # One sampled request.
    class Request
      attr_reader :action, :candidates, :sql_ms

      def initialize(action)
        @action = action
        @candidates = []
        @sql_ms = 0.0
      end

      # The controller's assigns, as the view gets them.
      def rendering(assigns)
        return if @render_start

        @render_start = now
        assigns.each do |name, value|
          next unless value.is_a?(ActiveRecord::Relation) && !value.loaded?
          next if value.is_a?(ActiveRecord::Associations::CollectionProxy)

          @candidates << Candidate.new(name, value, value.model.name)
        end
      end

      def loading(relation)
        candidate = @candidates.find { it.relation.equal?(relation) } if @render_start && !@measuring
        return yield unless candidate && !candidate.query_ms

        offset = now - @render_start
        @measuring = []
        begin
          yield
        ensure
          candidate.query_ms = @measuring.first || 0.0
          candidate.offset_ms = offset
          @measuring = nil
        end
      end

      def sql(ms, payload)
        return if payload[:cached] || payload[:name] == "SCHEMA" || payload[:async]

        @sql_ms += ms
        @measuring&.<<(ms)
      end

      def log_line
        return if @candidates.empty?

        list = @candidates.map do |c|
          c.query_ms ? format("@%s=%s:%.1f@%.1f", c.name, c.model, c.query_ms, c.offset_ms) : "@#{c.name}=#{c.model}:-"
        end
        format("%s %s sql=%.1f %s", TAG, action, @sql_ms, list.join(" "))
      end

      private

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC) * 1000.0
    end

    module ControllerHook
      def process_action(...)
        return super unless AsyncQueries.sample?

        AsyncQueries.track("#{self.class.name}##{action_name}") { super }
      end

      def view_assigns
        assigns = super
        AsyncQueries.current&.rendering(assigns)
        assigns
      end
    end

    module RelationHook
      def load(&)
        request = AsyncQueries.current
        return super unless request && !loaded?

        request.loading(self) { super }
      end
    end

    # Adds up the log lines from sampled requests.
    class Report
      Seen = Data.define(:name, :model, :query_ms, :offset_ms) do
        def loaded? = !query_ms.nil?
      end
      Sample = Data.define(:action, :sql_ms, :seen) do
        # Milliseconds the request would have saved with every loaded
        # candidate started when rendering began: in the order the view used
        # them, each one waits only for what's left of its query.
        def saving
          saved = 0.0
          seen.select(&:loaded?).sort_by(&:offset_ms).each do |c|
            wait = [c.query_ms - (c.offset_ms - saved), 0.0].max
            saved += c.query_ms - wait
          end
          saved
        end
      end

      LINE = /#{Regexp.escape(TAG)} (\S+) sql=([\d.]+) (.+)$/
      ITEM = /\A@(\w+)=([\w:]+):(?:-|([\d.]+)@([\d.]+))\z/

      attr_reader :samples

      def initialize(lines)
        @samples = lines.filter_map do |line|
          m = LINE.match(line.scrub) or next
          seen = m[3].split.filter_map do |item|
            i = ITEM.match(item) or next
            Seen.new(i[1], i[2], i[3]&.to_f, i[4]&.to_f)
          end
          Sample.new(m[1], m[2].to_f, seen)
        end
      end

      def report(io = $stdout, actions: 10)
        if @samples.empty?
          io.puts "no #{TAG} lines: set config.rails_minify.async_queries (e.g. 0.01) and collect the production log"
          return
        end

        io.puts "#{@samples.size} sampled requests with relations left unloaded for the view"
        by_action = @samples.group_by(&:action)
        ranked = by_action.max_by(actions) { |_, ss| ss.sum(&:saving) }
        ranked.each do |action, ss|
          savings = ss.map(&:saving)
          io.puts
          io.puts format("%s  n %d  saving mean %.1f ms, p90 %.1f ms (foreground SQL mean %.1f ms)",
            action, ss.size, mean(savings), pct(savings, 90), mean(ss.map(&:sql_ms)))
          ss.flat_map(&:seen).group_by(&:name).each do |name, cs|
            loaded = cs.select(&:loaded?)
            share = loaded.size * 100.0 / cs.size
            detail = if loaded.empty?
              "never loaded in the view"
            else
              format("loaded in %3.0f%%  query %5.1f ms  first used %5.1f ms into rendering",
                share, mean(loaded.map(&:query_ms)), mean(loaded.map(&:offset_ms)))
            end
            io.puts format("  @%-20s %-20s %s", name, cs.first.model, detail)
          end
        end
        io.puts
        io.puts "Saving: with each loaded relation's main query started with load_async in the controller, as an " \
                "estimate that assumes the database answers as fast in parallel. Worth it where it's a few ms or more " \
                "and the relation is loaded in most requests (otherwise load_async runs a query nobody reads). " \
                "load_async needs config.active_record.async_query_executor; check the result with minify:ab:report."
      end

      private

      def mean(xs) = xs.empty? ? 0.0 : xs.sum / xs.size

      def pct(xs, p)
        xs = xs.sort
        xs[[xs.size - 1, ((p / 100.0) * (xs.size - 1)).round].min]
      end
    end
  end
end
