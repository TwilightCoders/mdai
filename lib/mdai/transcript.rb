require_relative 'clock'

module Mdai
  # Normalized in-memory transcript: an ordered list of timed segments,
  # regardless of which source (embedded/yt-dlp/whisper) produced it.
  class Transcript
    include Enumerable

    Segment = Struct.new(:start_s, :end_s, :text, :speaker, keyword_init: true)

    attr_reader :segments

    def initialize(segments = [])
      @segments = segments.sort_by(&:start_s)
    end

    def each(&)
      segments.each(&)
    end

    def empty?
      segments.empty?
    end

    def size
      segments.size
    end

    def duration_s
      segments.map(&:end_s).max || 0.0
    end

    def speakers
      segments.map(&:speaker).compact.uniq
    end

    # Segments overlapping the [start_s, end_s) window (for chunking).
    def slice(start_s, end_s)
      self.class.new(segments.select { |s| s.start_s < end_s && s.end_s > start_s })
    end

    # Minimum overlap to treat a suffix/prefix match as a rolling-caption
    # artifact rather than coincidental shared words.
    MIN_OVERLAP = 12

    # Flatten rolling captions (YouTube auto-subs emit overlapping cues:
    # "the aim of this" / "the aim of this project was" / "project was" ...)
    # into a non-redundant stream. Two passes: drop cues that are pure
    # prefixes of their successor, then strip each cue's leading text that
    # duplicates its predecessor's tail. Roughly halves auto-sub token cost.
    def dedupe_overlaps
      kept = segments.reject.with_index do |segment, index|
        succ = segments[index + 1]
        succ && succ.speaker == segment.speaker && succ.text.start_with?(segment.text)
      end
      self.class.new(strip_rolling_overlaps(kept))
    end

    # Plain-text rendering for prompts: "[HH:MM:SS] SPEAKER: text" lines.
    def to_prompt_text
      segments.map do |s|
        prefix = s.speaker ? "#{s.speaker}: " : ''
        "[#{Clock.hhmmss(s.start_s)}] #{prefix}#{s.text}"
      end.join("\n")
    end

    # Markdown appendix rendering (same shape; kept separate so the two
    # can diverge without breaking prompts or golden files).
    def to_appendix_md
      to_prompt_text
    end

    private

    def strip_rolling_overlaps(kept)
      kept.each_with_object([]) do |segment, result|
        previous = result.last
        text = if previous && previous.speaker == segment.speaker
                 strip_leading_overlap(previous.text, segment.text)
               else
                 segment.text
               end
        next if text.empty?

        result << Segment.new(start_s: segment.start_s, end_s: segment.end_s,
                              text: text, speaker: segment.speaker)
      end
    end

    # Longest suffix of previous_text (>= MIN_OVERLAP chars, word-aligned)
    # that current_text starts with - stripped from current_text.
    def strip_leading_overlap(previous_text, current_text)
      max = [previous_text.length, current_text.length].min
      max.downto(MIN_OVERLAP) do |length|
        candidate = previous_text[-length..]
        next unless current_text.start_with?(candidate)
        next unless candidate == current_text || current_text[length] == ' ' || candidate.start_with?(' ')

        return current_text[length..].strip
      end
      current_text
    end
  end
end
