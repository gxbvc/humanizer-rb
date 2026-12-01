# frozen_string_literal: true

# The GXB API manifest (OpenAPI 3.1) of the Humanizer service, built from the
# gem's own data so it cannot drift from the code. The service serves it at
# GET /openapi.json. Write it with:
#
#   ruby -Ilib gxb-api/manifest.rb > gxb-api/openapi.json
#
# Contract: docs/service-contract.md in the gxb/api repo (sections 2.3 body_read,
# 3.3, 3.7). Every operation is a pure read: effects [], no cost, read token.

require "json"
require "digest"
require "humanizer"

module Humanizer
  module GxbApiManifest
    module_function

    def int(min = nil, max = nil)
      s = { "type" => "integer" }
      s["minimum"] = min if min
      s["maximum"] = max if max
      s
    end

    def num = { "type" => "number" }
    def str = { "type" => "string" }
    def arr(items) = { "type" => "array", "items" => items }
    def ref(name) = { "$ref" => "#/components/schemas/#{name}" }

    def obj(props, required: props.keys)
      { "type" => "object", "properties" => props, "required" => required, "additionalProperties" => false }
    end

    def text_field
      {
        "type" => "string", "minLength" => 1, "maxLength" => Report::MAX_TEXT_LENGTH,
        "description" => "The text to check, UTF-8, at most #{Report::MAX_TEXT_LENGTH} characters. " \
                         "It is not stored or logged.",
      }
    end

    def categories = Patterns::PATTERNS.map { |p| p.category.to_s }.uniq.sort
    def pattern_count = Patterns::PATTERNS.length

    def schemas
      stats_props = Stats::Result.members.to_h do |m|
        [m.to_s, m == :sentence_lengths ? arr(int(0)) : (%i[word_count unique_word_count sentence_count paragraph_count].include?(m) ? int(0) : num)]
      end
      category = obj({ "label" => str, "matches" => int(0), "weighted_score" => int(0), "patterns_detected" => arr(str) })
      {
        "Meta" => obj({ "engine" => { "type" => "string", "const" => "humanizer-rb" }, "engine_version" => str,
                        "pattern_count" => int(1) }),
        "Stats" => obj(stats_props),
        "Category" => category,
        "Categories" => obj(Analyzer::CATEGORY_LABELS.keys.to_h { |c| [c.to_s, ref("Category")] }),
        "Match" => obj({ "match" => str, "index" => int(0), "line" => int(1), "column" => int(1),
                         "suggestion" => { "type" => ["string", "null"] }, "confidence" => str },
                       required: %w[match line]),
        "Finding" => obj({ "pattern_id" => int(1, pattern_count), "pattern_name" => str,
                           "category" => { "type" => "string", "enum" => categories },
                           "description" => str, "weight" => int(0), "match_count" => int(1),
                           "matches" => arr(ref("Match")), "truncated" => { "type" => "boolean" } }),
        "ScoreReport" => obj({ "score" => int(0, 100), "pattern_score" => int(0, 100), "uniformity_score" => int(0, 100),
                               "total_matches" => int(0), "word_count" => int(0), "stats" => ref("Stats"),
                               "categories" => ref("Categories"), "findings" => arr(ref("Finding")), "summary" => str }),
        "Suggestion" => obj({ "pattern" => str, "pattern_id" => int(1, pattern_count),
                              "category" => { "type" => "string", "enum" => categories }, "weight" => int(0),
                              "text" => str, "line" => { "type" => ["integer", "null"] },
                              "column" => { "type" => ["integer", "null"] },
                              "suggestion" => { "type" => ["string", "null"] }, "confidence" => str },
                            required: %w[pattern pattern_id category weight text]),
        "StyleTip" => obj({ "metric" => str, "value" => { "type" => ["number", "null"] }, "tip" => str }),
        "SuggestionReport" => obj({ "score" => int(0, 100), "pattern_score" => int(0, 100),
                                    "uniformity_score" => int(0, 100), "word_count" => int(0), "total_issues" => int(0),
                                    "stats" => ref("Stats"), "critical" => arr(ref("Suggestion")),
                                    "important" => arr(ref("Suggestion")), "minor" => arr(ref("Suggestion")),
                                    "guidance" => arr(str), "style_tips" => arr(ref("StyleTip")) }),
        "Autofix" => obj({ "text" => str, "fixes" => arr(str) }),
        "Pattern" => obj({ "id" => int(1, pattern_count), "name" => str,
                           "category" => { "type" => "string", "enum" => categories },
                           "weight" => int(0), "description" => str }),
        "Error" => obj({ "error" => obj({ "code" => str, "message" => str, "details" => { "type" => "object" } },
                                        required: %w[code message]) }),
      }
    end

    def envelope(data) = obj({ "data" => data, "meta" => ref("Meta") })

    def errors
      {
        "401" => { "description" => "The token is not a gateway token for this service" },
        "403" => { "description" => "A read token on a write route, or a person who may not use the service" },
        "422" => { "description" => "Bad input: text_required, text_empty, text_not_utf8, text_too_long, pattern_ids_invalid",
                   "content" => { "application/json" => { "schema" => ref("Error") } } },
        "503" => { "description" => "Auth could not be reached" },
      }
    end

    def read(id, path, summary, description, body_props, data, required: ["text"])
      [path, { "post" => {
        "operationId" => "humanizer.#{id}.get",
        "summary" => summary,
        "description" => description,
        "x-gxb" => { "resource" => "humanizer.#{id}", "action" => "get", "effects" => [], "body_read" => true,
                     "idempotent" => true, "approval" => "none", "lifecycle" => "beta",
                     "authz" => { "target" => "caller" } },
        "requestBody" => { "required" => true, "content" => { "application/json" => {
          "schema" => obj(body_props, required: required),
        } } },
        "responses" => { "200" => { "description" => summary,
                                    "content" => { "application/json" => { "schema" => envelope(data) } } } }
          .merge(errors),
      } }]
    end

    def paths
      text_only = { "text" => text_field }
      [
        read("score_report", "/score_report", "Score a text for AI writing patterns",
             "The `humanizer analyze --json` report: score 0 to 100 (higher is more AI-like), pattern and " \
             "uniformity sub-scores, text statistics, matches per category, and findings with line, column and a " \
             "suggestion. A pure computation on the text: nothing is stored, sent or charged. `pattern_ids` " \
             "limits the detectors (see humanizer.pattern.list). Without `verbose`, a finding keeps its first 5 " \
             "matches and says `truncated: true`.",
             text_only.merge(
               "pattern_ids" => arr(int(1, pattern_count)).merge("minItems" => 1, "maxItems" => pattern_count,
                                                                  "uniqueItems" => true,
                                                                  "description" => "Only these detectors."),
               "verbose" => { "type" => "boolean", "default" => false, "description" => "Keep every match." },
             ), ref("ScoreReport")),
        read("suggestion_report", "/suggestion_report", "Suggestions to make a text sound less AI-written",
             "The `humanizer suggest --json` report: every match as a suggestion, grouped by weight (critical 4+, " \
             "important 2 to 3, minor 1), plus guidance and style tips from the statistics. It does not rewrite " \
             "the text (see humanizer.autofix.get). Nothing is stored, sent or charged.",
             text_only, ref("SuggestionReport")),
        read("text_stats", "/text_stats", "Text statistics",
             "The `humanizer stats --json` numbers: word, sentence and paragraph counts, burstiness, type-token " \
             "ratio, trigram repetition, Flesch-Kincaid grade and sentence lengths. Nothing is stored.",
             text_only, ref("Stats")),
        read("autofix", "/autofix", "Apply the safe mechanical fixes to a text",
             "The `autofix` part of `humanizer humanize --autofix --json`: straight quotes, fixed filler swaps " \
             "(\"in order to\" to \"to\", \"utilize\" to \"use\" and the like), and chatbot openers and closers " \
             "removed. Rule-based and deterministic: no model is called, nothing is stored. The answer is the new " \
             "text and the list of fixes; the caller decides whether to use it.",
             text_only, ref("Autofix")),
        ["/patterns", { "get" => {
          "operationId" => "humanizer.pattern.list",
          "summary" => "List the AI-writing pattern detectors",
          "description" => "All #{pattern_count} detectors with id, name, category, weight and description. One " \
                           "page: `has_more` is always false.",
          "x-gxb" => { "resource" => "humanizer.pattern", "action" => "list", "effects" => [], "idempotent" => true,
                       "approval" => "none", "lifecycle" => "beta", "authz" => { "collection" => "caller" } },
          "responses" => { "200" => { "description" => "The detectors", "content" => { "application/json" => {
            "schema" => obj({ "data" => arr(ref("Pattern")),
                              "meta" => obj({ "has_more" => { "type" => "boolean" },
                                              "next_cursor" => { "type" => ["string", "null"] },
                                              "engine" => str, "engine_version" => str, "pattern_count" => int(1) },
                                            required: %w[has_more next_cursor]) }),
          } } } }.merge(errors.slice("401", "403", "503")),
        } }],
      ].to_h
    end

    # info.version is a hash of everything else, so any change makes a new revision.
    def document
      body = { "paths" => paths, "components" => { "schemas" => schemas } }
      revision = "#{Humanizer::VERSION}+#{Digest::SHA256.hexdigest(JSON.generate(body))[0, 12]}"
      { "openapi" => "3.1.0",
        "info" => { "title" => "Humanizer", "version" => revision,
                    "description" => "AI-writing pattern scores from humanizer-rb #{Humanizer::VERSION}. " \
                                     "Pure computations: no effects, no cost, nothing stored." } }.merge(body)
    end
  end
end

puts JSON.pretty_generate(Humanizer::GxbApiManifest.document) if $PROGRAM_NAME == __FILE__
