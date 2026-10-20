# frozen_string_literal: true

require "test_helper"
require "open3"

class ABTest < Minitest::Test
  EXE = File.expand_path("../exe/rails-minify-ab", __dir__)

  def config
    Struct.new(:rails_minify, :ar_minimizer, :log_tags).new(ActiveSupport::OrderedOptions.new, ActiveSupport::OrderedOptions.new, [:request_id])
  end

  def test_group_b_gets_its_configuration_and_both_a_log_tag
    b = config
    b.rails_minify.ab = ->(c) { c.ar_minimizer.small_records = true }
    RailsMinify::Railtie.apply_ab(b, group: "B")
    assert_equal true, b.ar_minimizer.small_records
    assert_equal [:request_id, "minify:B"], b.log_tags

    a = config
    a.rails_minify.ab = ->(c) { c.ar_minimizer.small_records = true }
    RailsMinify::Railtie.apply_ab(a, group: "A")
    assert_nil a.ar_minimizer.small_records
    assert_equal [:request_id, "minify:A"], a.log_tags
  end

  def test_no_group_changes_nothing
    c = config
    c.rails_minify.ab = ->(_) { flunk }
    RailsMinify::Railtie.apply_ab(c, group: nil)
    assert_equal [:request_id], c.log_tags
  end

  def test_request_id_tag_added_to_pair_the_lines
    c = config
    c.log_tags = nil
    RailsMinify::Railtie.apply_ab(c, group: "A")
    assert_equal [:request_id, "minify:A"], c.log_tags
  end

  LOG = <<~LOG
    [1111] [minify:A] Started GET "/" for 1.2.3.4
    [2222] [minify:B] Processing by PagesController#home as HTML
    I, [2026-10-20T10:00:00.000000 #42]  INFO -- : [1111] [minify:A] Processing by PagesController#home as HTML
    2026-10-20T10:00:00Z [2222] [minify:B] Completed 200 OK in 40ms (Views: 20.0ms | ActiveRecord: 10.0ms (3 queries, 0 cached) | GC: 1.0ms)
    [1111] [minify:A] Completed 200 OK in 60ms (Views: 30.0ms | ActiveRecord: 20.0ms (3 queries, 0 cached) | GC: 2.0ms)
    [3333] [minify:B] Processing by Api::ThingsController#index as JSON
    [3333] [minify:B] Completed 500 Internal Server Error in 5ms
    [4444] Processing by PagesController#home as HTML
    [4444] Completed 200 OK in 99ms (Views: 1.0ms)
  LOG

  def test_report_pairs_lines_by_request_and_splits_groups
    report = RailsMinify::AB::Report.new(LOG.lines)
    assert_equal [["B", "PagesController#home HTML", 200, 40, 20.0, 10.0, 1.0],
                  ["A", "PagesController#home HTML", 200, 60, 30.0, 20.0, 2.0],
                  ["B", "Api::ThingsController#index JSON", 500, 5, 0.0, 0.0, 0.0]], report.requests.map { it.to_h.values }
    out = StringIO.new
    report.report(out)
    assert_includes out.string, "requests: A 1, B 2; 5xx: A 0, B 1"
    assert_match(/html\n  A: n     1  p50   60/, out.string)
    assert_includes out.string, "PagesController#home HTML"
    assert_includes out.string, "B-A: mean -20.0"
  end

  def test_report_without_tags_says_why
    out = StringIO.new
    RailsMinify::AB::Report.new(["[4444] Completed 200 OK in 99ms\n"]).report(out)
    assert_includes out.string, "no tagged requests"
  end

  def test_memory_per_group_from_proc
    Dir.mktmpdir do |proc_dir|
      { 10 => "A", 11 => "B", 12 => nil }.each do |pid, group|
        FileUtils.mkdir_p("#{proc_dir}/#{pid}")
        File.write("#{proc_dir}/#{pid}/environ", ["PATH=/bin", ("RAILS_MINIFY_GROUP=#{group}" if group)].compact.join("\0"))
        File.write("#{proc_dir}/#{pid}/cmdline", "app-#{group}\0")
        File.write("#{proc_dir}/#{pid}/smaps_rollup", "Rss:  #{400 * 1024} kB\nPss:  #{300 * 1024} kB\nPrivate_Dirty:  #{200 * 1024} kB\n")
      end
      out = StringIO.new
      RailsMinify::AB::Memory.report(out, proc_dir: proc_dir)
      assert_includes out.string, "A: PSS 300 MB, B: PSS 300 MB"
      assert_equal %w[A B], RailsMinify::AB::Memory.processes(proc_dir).map(&:group)
    end
  end

  CHILD = %(puts "\#{ENV["RAILS_MINIFY_GROUP"]} \#{ENV["WEB_CONCURRENCY"]}"; $stdout.flush; trap("TERM") { exit 0 }; sleep)

  def run_exe(env, *command)
    Open3.popen2e(env, EXE, *command) do |_, out, wait|
      lines = 2.times.map { out.gets.to_s.chomp }
      yield wait.pid
      [lines.sort, wait.value, out.read]
    end
  end

  def test_runs_two_groups_and_stops_both_cleanly
    lines, status, = run_exe({ "RAILS_MINIFY_AB" => "1", "WEB_CONCURRENCY" => "3" }, "ruby", "-e", CHILD) { Process.kill("TERM", it) }
    assert_equal ["A 1", "B 2"], lines
    assert_equal 0, status.exitstatus
  end

  def test_one_group_exiting_stops_the_other_and_fails
    child = %(puts "\#{ENV["RAILS_MINIFY_GROUP"]}"; $stdout.flush; ENV["RAILS_MINIFY_GROUP"] == "A" ? (sleep 0.3; exit 0) : sleep)
    lines, status, rest = run_exe({ "RAILS_MINIFY_AB" => "1", "WEB_CONCURRENCY" => "2" }, "ruby", "-e", child) {}
    assert_equal %w[A B], lines
    assert_equal 1, status.exitstatus
    assert_includes rest, "group A exited"
  end

  def test_without_ab_runs_the_command_itself
    out, status = Open3.capture2e({ "RAILS_MINIFY_AB" => nil }, EXE, "ruby", "-e", %(puts ENV["RAILS_MINIFY_GROUP"].inspect))
    assert_equal "nil\n", out
    assert status.success?
  end
end
