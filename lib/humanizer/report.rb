# frozen_string_literal: true

require "json"

module Humanizer
  # JSON-ready reports: the same numbers as the CLI's --json output, as plain
  # hashes with string keys (no Structs, no Symbols). The GXB API service
  # (docs/gxb-api.md) answers these hashes as `data`; the CLI prints them.
  #
  # Pure functions: no I/O, no clock, no randomness. The same text and options
  # always give the same report.
  module Report
    MAX_TEXT_LENGTH = 200_000

    # A caller's input was not usable. `code` is a stable error code.
    class InvalidInput < ArgumentError
      attr_reader :code, :field

      def initialize(code, message, field: nil)
        super(message)
        @code = code
        @field = field
      end
    end

    module_function

    # `analyze`: score, sub-scores, statistics, categories and findings.
    # `pattern_ids` limits the detectors; `verbose` keeps every match (else
    # at most 5 per pattern, with `truncated: true`).
    def score_report(text, pattern_ids: nil, verbose: false)
      text = check_text!(text)
      ids = check_pattern_ids!(pattern_ids)
      json_safe(Analyzer.analyze(text, verbose: verbose ? true : false, patterns_to_check: ids).to_h)
    end

    # `humanize` / `suggest`: the findings as prioritized suggestions
    # (critical, important, minor), guidance and style tips. No rewrite.
    def suggestion_report(text)
      text = check_text!(text)
      report = HumanizerEngine.humanize(text, autofix: false)
      report.delete(:autofix)
      json_safe(report)
    end

    # `stats`: statistical text analysis only.
    def text_stats(text)
      json_safe(Stats.compute(check_text!(text)).to_h)
    end

    # `humanize --autofix`: the safe mechanical fixes (fixed phrase swaps,
    # straight quotes, chatbot openers and closers). No model is called.
    def autofix(text)
      json_safe(HumanizerEngine.auto_fix(check_text!(text)))
    end

    def check_text!(text)
      raise InvalidInput.new("text_required", "text is required", field: "text") unless text.is_a?(String)

      text = text.dup.force_encoding(Encoding::UTF_8)
      raise InvalidInput.new("text_not_utf8", "text must be UTF-8", field: "text") unless text.valid_encoding?
      raise InvalidInput.new("text_empty", "text has no words", field: "text") if text.strip.empty?
      if text.length > MAX_TEXT_LENGTH
        raise InvalidInput.new("text_too_long", "text is longer than #{MAX_TEXT_LENGTH} characters", field: "text")
      end

      text
    end

    def check_pattern_ids!(ids)
      return nil if ids.nil?

      known = Patterns::PATTERNS.map(&:id)
      unless ids.is_a?(Array) && !ids.empty? && ids.all? { |i| i.is_a?(Integer) && known.include?(i) }
        raise InvalidInput.new("pattern_ids_invalid", "pattern_ids must be a list of pattern ids from 1 to #{known.max}",
                               field: "pattern_ids")
      end

      ids.uniq
    end

    # Structs become hashes, Symbols become strings, keys become strings.
    def json_safe(value)
      case value
      when Hash then value.to_h { |k, v| [k.to_s, json_safe(v)] }
      when Struct then json_safe(value.to_h)
      when Array then value.map { |v| json_safe(v) }
      when Symbol then value.to_s
      when Float then value.finite? ? value : nil
      else value
      end
    end
  end
end
