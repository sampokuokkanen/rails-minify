# frozen_string_literal: true

require "test_helper"
require "action_controller"

ActiveRecord::Schema.define do
  create_table(:profile_spots, force: true) { |t| t.string :name; t.integer :area_id }
  create_table(:profile_areas, force: true) { |t| t.string :name }
end

class ProfileArea < ActiveRecord::Base; end

class ProfileSpot < ActiveRecord::Base
  belongs_to :profile_area, foreign_key: :area_id
end

class ProfileSpotsController < ActionController::Base
  def index
    spots = ProfileSpot.where(name: %w[a b c]).order(:name).to_a
    names = spots.map { it.profile_area&.name } # one query per spot
    ProfileSpot.connection.select_all("SELECT 1 /* app:x */ WHERE 'x' = 'x'")
    render plain: names.join
  end
end

class SqlProfileTest < Minitest::Test
  def setup
    area = ProfileArea.create!(name: "Tokyo")
    %w[a b c].each { ProfileSpot.create!(name: it, area_id: area.id) }
    @log = StringIO.new
    RailsMinify::SqlProfile.install!(rate: 1.0, logger: Logger.new(@log, formatter: ->(*, msg) { "#{msg}\n" }))
  end

  def teardown
    RailsMinify::SqlProfile.install!(rate: nil)
    ProfileSpot.delete_all
    ProfileArea.delete_all
  end

  def get = ProfileSpotsController.action(:index).call(Rack::MockRequest.env_for("/"))

  def test_fingerprint_takes_values_out
    fp = RailsMinify::SqlProfile.method(:fingerprint)
    assert_equal %(SELECT "spots".* FROM "spots" WHERE "spots"."id" IN (?) AND name = ? LIMIT ?),
      fp.(%(/*action='index'*/ SELECT "spots".* FROM "spots"\n  WHERE "spots"."id" IN (1, 2, 3) AND name = 'it''s' LIMIT 10))
    assert_equal %(SELECT col_2024 FROM t WHERE a = ?), fp.(%(SELECT col_2024 FROM t WHERE a = 1.5))
  end

  def test_logs_queries_with_call_sites_and_totals
    get
    lines = @log.string.lines(chomp: true)
    total = lines.grep(/ total /).first
    assert_match(/\A\[rails-minify\] sql ProfileSpotsController#index total queries=5 sql=[\d.]+ instantiation=[\d.]+ records=6\z/, total)
    n_plus_one = lines.grep(/ProfileArea Load/).first
    assert_match(/ query 3x [\d.]+ms rows=3 test\/sql_profile_test\.rb:20 \| ProfileArea Load \| SELECT "profile_areas"\.\* FROM "profile_areas" WHERE "profile_areas"\."id" = \? LIMIT \?\z/, n_plus_one)
    spots = lines.grep(/ProfileSpot Load/).first
    assert_includes spots, %(WHERE "profile_spots"."name" IN (?) ORDER BY)
    assert_includes spots, "test/sql_profile_test.rb:19"
    assert_includes lines.grep(/SELECT \?/).first, "| SQL | SELECT ? WHERE ? = ?"
  end

  def test_off
    RailsMinify::SqlProfile.install!(rate: nil)
    get
    assert_empty @log.string
  end

  def test_report_with_plans
    get
    report = RailsMinify::SqlProfile::Report.new(@log.string.lines)
    out = StringIO.new
    report.report(out, explain: RailsMinify::SqlProfile::Report.sqlite_explainer)
    text = out.string
    assert_match(/1 sampled requests: SQL [\d.]+ ms, instantiation [\d.]+ ms, 5 queries, 6 records per request/, text)
    assert_match(/100\.0%  ProfileSpotsController#index/, text)
    assert_match(/ProfileArea Load  [\d.]+ ms per call, 3\.0 calls per request, 1\.0 rows per call/, text)
    assert_match(/at test\/sql_profile_test\.rb:20 \(ProfileSpotsController#index 1x\)/, text)
    assert_match(/plan: SEARCH profile_areas USING INTEGER PRIMARY KEY/, text)
    assert_match(/! full table scan of profile_spots/, text)
  end

  def test_flags
    flags = RailsMinify::SqlProfile::Report.flags(["SCAN spots", "SCAN spots USING INDEX i", "SEARCH a USING INDEX b (x=?)", "USE TEMP B-TREE FOR GROUP BY"])
    assert_equal ["full table scan of spots", "sorted or grouped without an index (group by)"], flags
  end
end
