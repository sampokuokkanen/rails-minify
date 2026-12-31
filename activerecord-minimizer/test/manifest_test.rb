# frozen_string_literal: true

require "test_helper"

class ManifestTest < Minitest::Test
  def test_round_trip
    json = ArMinimizer::Manifest.dump(index)
    loaded = ArMinimizer::Manifest.parse(json)
    assert_equal index, loaded
    assert_equal :string, loaded["name?"].query
    assert_equal json, ArMinimizer::Manifest.dump(loaded)
    assert_equal ArMinimizer::Manifest.digest(index), ArMinimizer::Manifest.digest(loaded)
  end

  def test_digest_changes_with_the_models
    refute_equal ArMinimizer::Manifest.digest(index), ArMinimizer::Manifest.digest(ArMinimizer::Index.from_models([User]))
  end

  def test_rejects_other_formats
    assert_raises(ArgumentError) { ArMinimizer::Manifest.parse('{"format": 99, "entries": {}}') }
  end

  def test_state
    Dir.mktmpdir do |dir|
      path = "#{dir}/ar_minimizer.json"
      assert_nil ArMinimizer::Manifest.state(path, index)
      File.write(path, ArMinimizer::Manifest.dump(index))
      assert_equal "up to date", ArMinimizer::Manifest.state(path, index)
      assert_match(/\Aout of date/, ArMinimizer::Manifest.state(path, ArMinimizer::Index.from_models([User])))
    end
  end

  # Manifests of 0.3 also list associations and scopes, which nothing reads now.
  def test_reads_the_previous_version
    data = JSON.parse(ArMinimizer::Manifest.dump(index))
    data["models"].each { it.merge!("associations" => { "posts" => ["Post", "many"] }, "scopes" => ["pending"]) }
    assert_equal index, ArMinimizer::Manifest.parse(JSON.dump(data))
  end
end
