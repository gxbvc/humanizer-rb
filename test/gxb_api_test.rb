# frozen_string_literal: true

require "test_helper"
require "json"
require "open3"
require "rbconfig"
require_relative "../gxb-api/manifest"

# Parity of the GXB API reports (Humanizer::Report, served by the Humanizer
# service) with the real CLI on fixed texts, plus the manifest and the answer
# schemas. See gxb-api/README.md.
class GxbApiTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  FIXTURES = Dir[File.join(ROOT, "test/fixtures/parity/*.txt")].sort
  CLI = File.join(ROOT, "bin/humanizer")
  MANIFEST = JSON.parse(File.read(File.join(ROOT, "gxb-api/openapi.json")))

  # The CLI's scores on the fixtures (humanizer-rb 0.2.0, 32 detectors). A
  # detector change moves these on purpose: update them with the changelog.
  GOLDEN_SCORES = {
    "01-chatbot-heavy.txt" => 70,
    "02-plain-note.txt" => 2,
    "03-markdown-report.txt" => 85,
    "04-quotes-and-dashes.txt" => 70,
    "05-psycholinguistic.txt" => 52,
    "06-long-essay.txt" => 1,
    "07-one-line.txt" => 54,
  }.freeze

  def cli(*args, path)
    out, err, status = Open3.capture3(RbConfig.ruby, CLI, *args, "-f", path)
    assert status.success?, "humanizer #{args.join(' ')}: #{err}"
    JSON.parse(out)
  end

  def text(path) = File.read(path)

  def test_there_are_fixed_texts
    assert_equal GOLDEN_SCORES.keys.sort, FIXTURES.map { |f| File.basename(f) }
  end

  def test_score_report_matches_cli_analyze_and_score
    FIXTURES.each do |f|
      report = Humanizer::Report.score_report(text(f))
      assert_equal cli("analyze", "--json", f), report, File.basename(f)
      assert_equal cli("score", "--json", f)["score"], report["score"], File.basename(f)
      assert_equal GOLDEN_SCORES.fetch(File.basename(f)), report["score"], File.basename(f)
      verbose = Humanizer::Report.score_report(text(f), verbose: true)
      assert_equal cli("analyze", "--json", "--verbose", f), verbose, "#{File.basename(f)} verbose"
    end
  end

  def test_pattern_ids_match_cli_patterns
    FIXTURES.each do |f|
      report = Humanizer::Report.score_report(text(f), pattern_ids: [1, 7, 13, 19])
      assert_equal cli("analyze", "--json", "--patterns", "1,7,13,19", f), report, File.basename(f)
    end
  end

  def test_suggestion_report_matches_cli_suggest
    FIXTURES.each do |f|
      expected = cli("suggest", "--json", f)
      assert_nil expected.delete("autofix"), "suggest never rewrites"
      assert_equal expected, Humanizer::Report.suggestion_report(text(f)), File.basename(f)
    end
  end

  def test_text_stats_match_cli_stats
    FIXTURES.each do |f|
      assert_equal cli("stats", "--json", f), Humanizer::Report.text_stats(text(f)), File.basename(f)
    end
  end

  def test_autofix_matches_cli_humanize_autofix
    FIXTURES.each do |f|
      assert_equal cli("humanize", "--autofix", "--json", f)["autofix"], Humanizer::Report.autofix(text(f)),
                   File.basename(f)
    end
  end

  # The humanizer installed on PATH (the gem people run today). Its --json
  # printed `stats` as a Ruby inspect string before this change, so stats are
  # compared only when it prints an object.
  def test_installed_cli_on_path_agrees
    path = ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).map { |d| File.join(d, "humanizer") }
               .find { |p| File.executable?(p) }
    skip "no humanizer on PATH" unless path
    FIXTURES.each do |f|
      out, _err, status = Open3.capture3(path, "analyze", "--json", "-f", f)
      skip "installed humanizer failed" unless status.success?
      installed = JSON.parse(out)
      report = Humanizer::Report.score_report(text(f))
      if installed["stats"].is_a?(String)
        installed.delete("stats")
        report = report.reject { |k, _| k == "stats" }
      end
      assert_equal installed, report, "#{File.basename(f)} against #{path}"
    end
  end

  def test_reports_are_deterministic
    FIXTURES.each do |f|
      t = text(f)
      assert_equal Humanizer::Report.score_report(t), Humanizer::Report.score_report(t.dup)
      assert_equal Humanizer::Report.suggestion_report(t), Humanizer::Report.suggestion_report(t.dup)
      assert_equal Humanizer::Report.autofix(t), Humanizer::Report.autofix(t.dup)
    end
  end

  def test_bad_input_has_stable_codes
    {
      nil => "text_required",
      42 => "text_required",
      "" => "text_empty",
      " \n\t" => "text_empty",
      "a" * (Humanizer::Report::MAX_TEXT_LENGTH + 1) => "text_too_long",
      "\xFF\xFE".dup.force_encoding("BINARY") => "text_not_utf8",
    }.each do |input, code|
      e = assert_raises(Humanizer::Report::InvalidInput) { Humanizer::Report.score_report(input) }
      assert_equal code, e.code
      assert_equal "text", e.field
    end
    [[], [0], [33], ["1"], "1,2"].each do |ids|
      e = assert_raises(Humanizer::Report::InvalidInput) { Humanizer::Report.score_report("Hello there.", pattern_ids: ids) }
      assert_equal "pattern_ids_invalid", e.code
    end
    assert Humanizer::Report.score_report("a" * Humanizer::Report::MAX_TEXT_LENGTH)
  end

  # ── Manifest ───────────────────────────────────────────

  def test_manifest_file_is_the_generated_document
    assert_equal JSON.parse(JSON.generate(Humanizer::GxbApiManifest.document)), MANIFEST,
                 "run: ruby -Ilib gxb-api/manifest.rb > gxb-api/openapi.json"
  end

  def test_every_operation_is_a_pure_read
    ops = MANIFEST["paths"].flat_map { |_, by_method| by_method.map { |m, op| [m, op] } }
    assert_equal 5, ops.length
    ops.each do |method, op|
      x = op["x-gxb"]
      assert_equal [], x["effects"], op["operationId"]
      assert_includes %w[get list], x["action"]
      refute x.key?("cost"), "no model, no provider: no cost"
      refute x.key?("idempotency"), "no effects: no idempotency declaration"
      if method == "post"
        assert_equal true, x["body_read"], "#{op['operationId']}: text goes in the body, never the query"
        assert_equal "get", x["action"]
      else
        refute x.key?("body_read")
      end
    end
  end

  def test_revision_changes_with_the_document
    doc = Humanizer::GxbApiManifest.document
    body = doc.reject { |k, _| %w[openapi info].include?(k) }
    assert_equal "#{Humanizer::VERSION}+#{Digest::SHA256.hexdigest(JSON.generate(body))[0, 12]}", doc["info"]["version"]
  end

  # ── Answer schemas ─────────────────────────────────────

  def test_reports_match_the_declared_schemas
    FIXTURES.each do |f|
      t = text(f)
      {
        "ScoreReport" => Humanizer::Report.score_report(t, verbose: true),
        "SuggestionReport" => Humanizer::Report.suggestion_report(t),
        "Stats" => Humanizer::Report.text_stats(t),
        "Autofix" => Humanizer::Report.autofix(t),
      }.each do |name, value|
        errors = []
        validate(value, { "$ref" => "#/components/schemas/#{name}" }, "#{File.basename(f)}:#{name}", errors)
        assert_empty errors, errors.first(5).join("\n")
      end
    end
  end

  private

  # A small JSON Schema check for the keywords the manifest uses.
  def validate(value, schema, path, errors)
    if (r = schema["$ref"])
      return validate(value, MANIFEST.dig(*r.delete_prefix("#/").split("/")), path, errors)
    end

    types = Array(schema["type"])
    unless types.empty? || types.any? { |t| type_ok?(value, t) }
      return errors << "#{path}: #{value.inspect[0, 60]} is not #{types.join('|')}"
    end
    errors << "#{path}: not in enum" if schema["enum"] && !schema["enum"].include?(value)
    errors << "#{path}: not const" if schema.key?("const") && schema["const"] != value
    errors << "#{path}: below minimum" if schema["minimum"] && value.is_a?(Numeric) && value < schema["minimum"]
    errors << "#{path}: above maximum" if schema["maximum"] && value.is_a?(Numeric) && value > schema["maximum"]
    case value
    when Hash
      props = schema["properties"] || {}
      (schema["required"] || []).each { |k| errors << "#{path}: missing #{k}" unless value.key?(k) }
      value.each do |k, v|
        if props[k]
          validate(v, props[k], "#{path}/#{k}", errors)
        elsif schema["additionalProperties"] == false
          errors << "#{path}: unknown field #{k}"
        end
      end
    when Array
      value.each_with_index { |v, i| validate(v, schema["items"], "#{path}/#{i}", errors) } if schema["items"]
    end
  end

  def type_ok?(value, type)
    case type
    when "object" then value.is_a?(Hash)
    when "array" then value.is_a?(Array)
    when "string" then value.is_a?(String)
    when "integer" then value.is_a?(Integer)
    when "number" then value.is_a?(Numeric)
    when "boolean" then [true, false].include?(value)
    when "null" then value.nil?
    else true
    end
  end
end
