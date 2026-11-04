# frozen_string_literal: true

require "test_helper"
require "action_controller"

ActiveRecord::Schema.define do
  create_table(:async_posts, force: true) { |t| t.string :title }
  create_table(:async_comments, force: true) { |t| t.integer :async_post_id }
end

class AsyncPost < ActiveRecord::Base
  has_many :async_comments
end

class AsyncComment < ActiveRecord::Base; end

class AsyncPostsController < ActionController::Base
  def index
    @posts = AsyncPost.order(:id)
    @comments = AsyncComment.where(async_post_id: 1)
    @unused = AsyncPost.where(title: "x")
    @counted = AsyncPost.all
    @loaded = AsyncPost.all.load
    @association = AsyncPost.first.async_comments
    render inline: "<%= @posts.map(&:title).join %><%= @comments.to_a.size %><%= @counted.size %><%= @association.to_a.size %>"
  end

  def json
    @posts = AsyncPost.all
    render json: { ok: true }
  end
end

class AsyncQueriesTest < Minitest::Test
  def setup
    AsyncPost.create!(title: "a")
    @log = StringIO.new
    RailsMinify::AsyncQueries.install!(rate: 1.0, logger: Logger.new(@log, formatter: ->(*, msg) { "#{msg}\n" }))
  end

  def teardown
    RailsMinify::AsyncQueries.install!(rate: nil)
    AsyncPost.delete_all
  end

  def get(action)
    AsyncPostsController.action(action).call(Rack::MockRequest.env_for("/"))
  end

  def test_logs_the_relations_the_view_loaded
    status, = get(:index)
    assert_equal 200, status
    line = @log.string.lines.grep(/load_async/).first
    assert_match(/\A\[rails-minify\] load_async AsyncPostsController#index sql=[\d.]+ /, line)
    assert_match(/@posts=AsyncPost:[\d.]+@[\d.]+/, line)
    assert_match(/@comments=AsyncComment:[\d.]+@[\d.]+/, line)
    assert_includes line, "@unused=AsyncPost:-"
    assert_includes line, "@counted=AsyncPost:-" # counted, never loaded
    refute_includes line, "@loaded"
    refute_includes line, "@association"
  end

  def test_nothing_logged_without_rendering_a_view_or_when_off
    get(:json)
    assert_empty @log.string

    RailsMinify::AsyncQueries.install!(rate: nil, logger: Logger.new(@log))
    get(:index)
    assert_empty @log.string
  end

  def test_report_estimates_the_saving
    lines = [
      # @a used at once; @b used 10 ms later, after @a's 8 ms in the foreground:
      # @a waits all 8 ms, @b's 5 ms are done by the time it's needed.
      "x [abc] [rails-minify] load_async PostsController#index sql=20.0 @a=Post:8.0@0.0 @b=Comment:5.0@10.0 @c=Post:-\n",
      "[rails-minify] load_async PostsController#index sql=20.0 @a=Post:8.0@0.0 @b=Comment:5.0@10.0 @c=Post:-\n",
      "Completed 200 OK in 30ms\n",
    ]
    report = RailsMinify::AsyncQueries::Report.new(lines)
    assert_equal 2, report.samples.size
    assert_in_delta 5.0, report.samples.first.saving

    out = StringIO.new
    report.report(out)
    assert_match(/PostsController#index  n 2  saving mean 5\.0 ms/, out.string)
    assert_match(/@a\s+Post\s+loaded in 100%  query   8\.0 ms/, out.string)
    assert_match(/@c\s+Post\s+never loaded/, out.string)
  end

  def test_saving_when_queries_overlap_rendering
    sample = ->(items) { RailsMinify::AsyncQueries::Report.new(["[rails-minify] load_async A#b sql=1.0 #{items}"]).samples.first.saving }
    assert_in_delta 4.0, sample.("@a=X:4.0@20.0") # used after 20 ms of rendering: all of it hidden
    assert_in_delta 3.0, sample.("@a=X:10.0@3.0") # 3 ms of rendering to hide it behind
    assert_in_delta 0.0, sample.("@a=X:10.0@0.0")
  end

  def test_doctor_reports_load_async_without_an_executor
    dir = Dir.mktmpdir
    FileUtils.mkdir_p("#{dir}/app/controllers")
    File.write("#{dir}/app/controllers/posts_controller.rb", "@posts = Post.all.load_async\n")
    finding = RailsMinify::Doctor.new(root: dir, env: {}, async_executor: nil).findings.find { it.check == :load_async_executor }
    assert_includes finding.found, "app/controllers/posts_controller.rb calls load_async"
    assert_empty RailsMinify::Doctor.new(root: dir, env: {}, async_executor: :global_thread_pool).findings
    assert_empty RailsMinify::Doctor.new(root: dir, env: {}).findings
  ensure
    FileUtils.rm_rf(dir)
  end
end
