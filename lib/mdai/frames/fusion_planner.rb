module Mdai
  module Frames
    # Pass 3: fuse the two candidate sets into one budgeted plan.
    #
    # Scene delta answers "the picture changed" - visual events with no
    # verbal cue. Transcript salience answers "this moment matters" -
    # semantic importance with no visual cue. Neither alone covers a real
    # video: a talking head has near-zero visual delta but may carry the
    # key claim; a silent screencast has no transcript signal but constant
    # visual change. This merges them, snapping each candidate to a
    # visually settled frame, allocating a fixed budget by information
    # density, and guaranteeing no stretch goes entirely unseen.
    #
    # Pure logic - fully unit tested, no ffmpeg and no agent.
    class FusionPlanner
      Candidate = Struct.new(:seconds, :sources, :reason, :delta_score, keyword_init: true) do
        # Provenance for the final document: why is the agent looking at this frame?
        def provenance
          parts = []
          parts << "cue: #{reason}" if reason && !reason.empty?
          parts << format('visual change %.2f', delta_score) if delta_score&.positive?
          parts << 'coverage' if sources.include?(:coverage)
          parts.join('; ')
        end
      end

      # Candidates within this many seconds are the same moment.
      MERGE_TOLERANCE_S = 2.0
      # Fraction of budget reserved for transcript nominations when both
      # signals are present (the rest goes to visual peaks + coverage).
      TRANSCRIPT_SHARE = 0.5
      # A stretch longer than this multiple of average spacing is "blind".
      COVERAGE_GAP_FACTOR = 3.0

      attr_reader :budget, :duration_s

      def initialize(budget:, duration_s:)
        @budget = budget
        @duration_s = duration_s.to_f
      end

      # → [Candidate] sorted by time, at most `budget` entries.
      def plan(delta_curve: nil, nominations: [])
        curve = delta_curve unless delta_curve&.empty?
        candidates = from_transcript(nominations, curve) + from_delta(curve, nominations)
        candidates = merge_nearby(candidates)
        # Coverage fills gaps between real candidates; with no signal at
        # all there is nothing to cover, and the caller falls back.
        return [] if candidates.empty?

        trim(fill_coverage(candidates, curve))
      end

      private

      # Transcript cues, each snapped to the nearest settled frame so we
      # capture the thing being pointed at rather than a transition blur.
      def from_transcript(nominations, curve)
        return [] if nominations.nil? || nominations.empty?

        share = curve ? (budget * TRANSCRIPT_SHARE).ceil : budget
        nominations.first(share).map do |nomination|
          seconds = nomination[:seconds].to_f
          settled = curve ? curve.settled_near(seconds) : seconds
          Candidate.new(seconds: settled, sources: [:transcript],
                        reason: nomination[:reason], delta_score: curve&.score_at(settled))
        end
      end

      # Visual peaks fill whatever the transcript did not claim.
      def from_delta(curve, nominations)
        return [] unless curve

        claimed = nominations.nil? ? 0 : [nominations.size, (budget * TRANSCRIPT_SHARE).ceil].min
        remaining = budget - claimed
        return [] unless remaining.positive?

        curve.peaks(count: remaining).map do |peak|
          Candidate.new(seconds: peak.t, sources: [:delta], reason: nil, delta_score: peak.score)
        end
      end

      # Same moment nominated by both passes becomes one frame carrying
      # both provenances - and sorts first when the budget is tight.
      def merge_nearby(candidates)
        candidates.sort_by(&:seconds).each_with_object([]) do |candidate, result|
          previous = result.last
          if previous && (candidate.seconds - previous.seconds).abs <= MERGE_TOLERANCE_S
            # A transcript timestamp was deliberately snapped to a settled
            # frame, so it wins over a raw peak time (which sits ON the
            # transition we want to avoid photographing).
            if candidate.sources.include?(:transcript) && !previous.sources.include?(:transcript)
              previous.seconds = candidate.seconds
            end
            previous.sources = (previous.sources + candidate.sources).uniq
            previous.reason ||= candidate.reason
            previous.delta_score = [previous.delta_score || 0.0, candidate.delta_score || 0.0].max
          else
            result << candidate
          end
        end
      end

      # No stretch of the video should be entirely unseen, however quiet.
      def fill_coverage(candidates, curve)
        return candidates unless duration_s.positive? && budget.positive?

        max_gap = (duration_s / budget) * COVERAGE_GAP_FACTOR
        filled = candidates.dup
        previous_t = 0.0
        (candidates.map(&:seconds) + [duration_s]).each do |boundary|
          while boundary - previous_t > max_gap
            previous_t += max_gap
            settled = curve ? curve.settled_near(previous_t) : previous_t
            filled << Candidate.new(seconds: settled, sources: [:coverage],
                                    reason: nil, delta_score: curve&.score_at(settled))
          end
          previous_t = boundary
        end
        merge_nearby(filled)
      end

      # Over budget: keep the best-supported moments. Frames nominated by
      # BOTH signals rank first, then transcript cues, then visual peaks,
      # then bare coverage.
      def trim(candidates)
        return candidates.sort_by(&:seconds) if candidates.size <= budget

        candidates.sort_by { |c| [-rank(c), -(c.delta_score || 0.0)] }
                  .first(budget)
                  .sort_by(&:seconds)
      end

      def rank(candidate)
        return 3 if candidate.sources.include?(:transcript) && candidate.sources.include?(:delta)
        return 2 if candidate.sources.include?(:transcript)
        return 1 if candidate.sources.include?(:delta)

        0
      end
    end
  end
end
