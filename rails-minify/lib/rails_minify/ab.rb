# frozen_string_literal: true

module RailsMinify
  # Compares a change against the app without it, under the same traffic: the
  # server runs twice on one port (SO_REUSEPORT), half the workers each, as
  # groups A and B (exe/rails-minify-ab). RAILS_MINIFY_GROUP tells a process
  # its group, config.rails_minify.ab changes group B's configuration, and a
  # log tag per group lets AB::Report compare them. One hour is enough to see
  # a large difference, not to rule one out: run it again before believing a
  # small one.
  module AB
    GROUPS = %w[A B].freeze

    def self.group
      group = ENV["RAILS_MINIFY_GROUP"].to_s.upcase
      group if GROUPS.include?(group)
    end

    def self.log_tag(group = self.group) = "minify:#{group}"

    # Request log lines, as Rails writes them with config.log_tags, from any
    # log the tags survive in (kamal app logs, docker logs, a log file).
    class Report
      Request = Data.define(:group, :action, :status, :total, :views, :db, :gc)

      TAGS = /((?:\[[^\]]*\] )+)/
      PROCESSING = /#{TAGS}Processing by (\S+) as (\S+)/
      COMPLETED = /#{TAGS}Completed (\d{3}) .*? in (\d+)ms(?: \((.*)\))?/

      attr_reader :requests

      def initialize(lines)
        actions = {}
        @requests = []
        lines.each do |line|
          line = line.scrub
          if (m = PROCESSING.match(line))
            group, key = tags(m[1])
            actions[key] = "#{m[2]} #{m[3]}" if group
          elsif (m = COMPLETED.match(line))
            group, key = tags(m[1])
            next unless group

            details = m[4].to_s
            ms = ->(name) { details[/#{name}: ([\d.]+)ms/, 1].to_f }
            @requests << Request.new(group, actions.delete(key) || "?", m[2].to_i, m[3].to_i,
              ms.("Views"), ms.("ActiveRecord"), ms.("GC"))
          end
        end
      end

      def report(io = $stdout, actions: 10)
        ok = @requests.select { it.status < 400 }
        io.puts "requests: #{GROUPS.map { |g| "#{g} #{@requests.count { it.group == g }}" }.join(", ")}; " \
                "5xx: #{GROUPS.map { |g| "#{g} #{@requests.count { it.group == g && it.status >= 500 }}" }.join(", ")}"
        if @requests.empty?
          io.puts "no tagged requests: is the log from processes started by rails-minify-ab, with RAILS_MINIFY_AB set?"
          return
        end

        io.puts
        section(io, "all", ok)
        section(io, "html", ok.select { it.action.end_with?(" HTML") })
        by_action = ok.select { it.action.end_with?(" HTML") }.group_by(&:action)
        by_action.max_by(actions) { |_, rs| rs.size }.each { |action, rs| section(io, action, rs) }
        io.puts
        io.puts "B-A: difference of the means with a 95% interval. An interval that includes 0 is no difference " \
                "this window can show; one that doesn't is worth another window (requests aren't independent, " \
                "so the interval is optimistic)."
      end

      private

      def tags(text)
        list = text.scan(/\[([^\]]*)\]/).flatten
        group = list.find { it.start_with?("minify:") }&.delete_prefix("minify:")
        [group, (list - ["minify:#{group}"]).join(" ")] if GROUPS.include?(group)
      end

      def section(io, title, requests)
        a, b = GROUPS.map { |g| requests.select { it.group == g } }
        io.puts title
        { "A" => a, "B" => b }.each { |g, rs| io.puts "  #{g}: #{summary(rs)}" }
        io.puts "  B-A: #{difference(a, b)}" unless a.empty? || b.empty?
      end

      def summary(rs)
        return "-" if rs.empty?

        t = rs.map(&:total)
        format("n %5d  p50 %4d  p90 %4d  p99 %4d  mean %6.1f  views %5.1f  AR %5.1f  GC %4.2f ms",
          t.size, pct(t, 50), pct(t, 90), pct(t, 99), mean(t), mean(rs.map(&:views)), mean(rs.map(&:db)), mean(rs.map(&:gc)))
      end

      def difference(a, b)
        %i[total views db gc].map do |field|
          x, y = a.map(&field), b.map(&field)
          d = mean(y) - mean(x)
          half = 1.96 * Math.sqrt(variance(x) / x.size + variance(y) / y.size)
          label = { total: "mean", views: "views", db: "AR", gc: "GC" }[field]
          format("%s %+.1f (%+.1f..%+.1f)", label, d, d - half, d + half)
        end.join("  ")
      end

      def pct(xs, p)
        xs = xs.sort
        xs[[xs.size - 1, ((p / 100.0) * (xs.size - 1)).round].min]
      end

      def mean(xs) = xs.empty? ? 0.0 : xs.sum.to_f / xs.size

      def variance(xs)
        return 0.0 if xs.size < 2

        m = mean(xs)
        xs.sum { (it - m)**2 } / (xs.size - 1)
      end
    end

    # Memory of the processes in each group, from /proc (Linux; run it where
    # the server runs, e.g. bin/kamal app exec). PSS counts pages shared with
    # other processes (the preloaded parent's) in part, so the groups' totals
    # compare what each costs.
    module Memory
      Entry = Data.define(:pid, :group, :title, :rss, :pss, :private_dirty)

      def self.processes(proc_dir = "/proc")
        Dir["#{proc_dir}/[0-9]*"].filter_map do |dir|
          environ = File.binread("#{dir}/environ") rescue next
          group = environ.split("\0").find { it.start_with?("RAILS_MINIFY_GROUP=") }&.delete_prefix("RAILS_MINIFY_GROUP=")
          next unless GROUPS.include?(group)

          rollup = File.read("#{dir}/smaps_rollup") rescue next
          kb = ->(name) { rollup[/^#{name}:\s+(\d+) kB/, 1].to_i }
          title = (File.binread("#{dir}/cmdline").tr("\0", " ").strip rescue "")
          Entry.new(File.basename(dir).to_i, group, title, kb.("Rss"), kb.("Pss"), kb.("Private_Dirty"))
        end.sort_by { [it.group, it.pid] }
      end

      def self.report(io = $stdout, proc_dir: "/proc")
        list = processes(proc_dir)
        if list.empty?
          io.puts "no processes with RAILS_MINIFY_GROUP in #{proc_dir}: run this where the server runs, with RAILS_MINIFY_AB set"
          return
        end

        list.each do |p|
          io.puts format("%-2s %7d  rss %5d  pss %5d  private %5d MB  %s", p.group, p.pid, p.rss / 1024, p.pss / 1024, p.private_dirty / 1024, p.title[0, 50])
        end
        io.puts GROUPS.map { |g| "#{g}: PSS #{list.select { it.group == g }.sum(&:pss) / 1024} MB" }.join(", ")
      end
    end
  end
end
