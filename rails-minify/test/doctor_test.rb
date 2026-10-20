# frozen_string_literal: true

require "test_helper"

class DoctorTest < Minitest::Test
  def doctor(files = {}, env: {}, **options)
    @dir = Dir.mktmpdir
    files.each do |path, content|
      FileUtils.mkdir_p(File.dirname(File.join(@dir, path)))
      File.write(File.join(@dir, path), content)
    end
    RailsMinify::Doctor.new(root: @dir, env: env, **options)
  end

  def checks(doctor) = doctor.findings.map(&:check)

  def teardown
    FileUtils.rm_rf(@dir) if @dir
  end

  FALCON_GOOD = <<~RUBY
    service "app" do
      preload "config/preload.rb"
      count ENV.fetch("WEB_CONCURRENCY", 2).to_i
    end
  RUBY
  PRELOAD_GOOD = %(require_relative "environment"\nProcess.warmup\n)

  def test_nothing_found_on_a_good_setup
    d = doctor({ "config/falcon.rb" => FALCON_GOOD, "config/preload.rb" => PRELOAD_GOOD,
                 "config/deploy.yml" => "env:\n  clear:\n    WEB_CONCURRENCY: 6\n    RUBYOPT: --zjit-disable --zjit-call-threshold=2\n" },
      gems: { "async-service" => "0.25.0" })
    assert_empty d.findings
    out = StringIO.new
    d.report(out)
    assert_match(/nothing found/, out.string)
  end

  def test_jit_turned_on_before_boot
    d = doctor({ "config/deploy.yml" => "env:\n  clear:\n    RUBY_ZJIT_ENABLE: 1\n",
                 "Dockerfile" => "FROM ruby\nENV RAILS_ENV=production \\\n    RUBYOPT=\"--yjit --enable-frozen-string-literal\"\n" },
      env: { "RUBY_YJIT_ENABLE" => "0" }, jit_at_boot: [:zjit])
    finding = d.findings.find { it.check == :jit_before_boot }
    assert_includes finding.found, "RUBY_ZJIT_ENABLE=1 (config/deploy.yml)"
    assert_includes finding.found, "--yjit (Dockerfile)"
    assert_includes finding.found, "ZJIT was already on when Rails loaded"
    refute_includes finding.found, "RUBY_YJIT_ENABLE"
    assert_includes finding.fix, "config.rails_minify.zjit = true"
  end

  def test_jit_exported_in_the_entrypoint
    d = doctor({ "bin/docker-entrypoint" => "#!/bin/bash -e\nexport RUBY_ZJIT_ENABLE=1\nexec \"$@\"\n" })
    assert_includes d.findings.first.found, "RUBY_ZJIT_ENABLE=1 (bin/docker-entrypoint)"
  end

  def test_jit_options_without_disable
    d = doctor(env: { "RUBYOPT" => "--zjit-call-threshold=2" })
    assert_equal [:jit_options], checks(d)
    assert_includes d.findings.first.fix, %(RUBYOPT="--zjit-disable --zjit-call-threshold=2")
    # --zjit itself is reported as turned on before boot, not twice
    assert_equal [:jit_before_boot], checks(doctor(env: { "RUBYOPT" => "--zjit --zjit-call-threshold=2" }))
  end

  def test_falcon_without_preload
    d = doctor({ "config/falcon.rb" => "service 'app' do\n  count 4\nend\n", "config/preload.rb" => PRELOAD_GOOD })
    assert_equal [:falcon_preload], checks(d)
    assert_match "config/preload.rb exists, but config/falcon.rb doesn't preload it", d.findings.first.found
    # one worker: nothing to share
    assert_empty doctor({ "falcon.rb" => "service 'app' do\n  count 1\nend\n" }).findings
  end

  def test_heap_warmed_up_after_the_fork
    files = { "config/falcon.rb" => FALCON_GOOD, "config/preload.rb" => %(require_relative "environment"\n) }
    assert_equal [:heap_warmup], checks(doctor(files, gems: { "async-service" => "0.25.0" }))
    assert_empty doctor(files, gems: { "async-service" => "0.26.0" }).findings
  end

  def test_falcon_ignores_web_concurrency
    d = doctor({ "config/falcon.rb" => %(service "app" do\n  preload "config/preload.rb"\nend\n), "config/preload.rb" => PRELOAD_GOOD,
                 "config/deploy.yml" => "servers:\n  web:\n    hosts: [1.2.3.4]\n    env:\n      clear:\n        WEB_CONCURRENCY: 6\n" })
    assert_equal [:worker_count], checks(d)
    assert_includes d.findings.first.found, "WEB_CONCURRENCY=6 (config/deploy.yml)"
  end

  def test_puma_without_preload
    assert_equal [:puma_preload], checks(doctor({ "config/puma.rb" => "workers 4\npreload_app! false\n" }))
    assert_empty doctor({ "config/puma.rb" => "workers 4\n" }).findings
  end

  def test_sentry_breadcrumbs
    d = doctor({ "config/initializers/sentry.rb" => "Sentry.init do |config|\n  config.breadcrumbs_logger = [:active_support_logger, :http_logger]\nend\n" })
    assert_equal [:sentry_breadcrumbs], checks(d)
    assert_includes d.findings.first.found, "config/initializers/sentry.rb"
    assert_equal [:sentry_breadcrumbs], checks(doctor(sentry_breadcrumbs: [:active_support_logger]))
    assert_empty doctor({ "config/initializers/sentry.rb" => "config.breadcrumbs_logger = [:monotonic_active_support_logger]\n" }).findings
  end

  def test_unreadable_deploy_yml_is_skipped
    assert_empty doctor({ "config/deploy.yml" => "env: [<%= raise %>" }).findings
  end

  def test_rake_task_reports_and_never_fails
    require "rake"
    Rails.application.load_tasks unless Rake::Task.task_defined?("minify:doctor")
    out, = capture_io { Rake::Task["minify:doctor"].execute }
    assert_match(/\Aminify:doctor: 7 checks/, out)
  end
end
