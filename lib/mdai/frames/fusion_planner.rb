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
        spread_select(nominations, share).map do |nomination|
          seconds = nomination[:seconds].to_f
          settled = curve ? curve.settled_near(seconds) : seconds
          Candidate.new(seconds: settled, sources: [:transcript],
                        reason: nomination[:reason], delta_score: curve&.score_at(settled))
        end
      end

      # Nominations arrive sorted by time, so taking the first N would mean
      # taking the EARLIEST N - on a 10-minute video with 40 cues that
      # sourced every retained cue from the first 90 seconds. Bucket the
      # timeline instead so the kept cues span it.
      def spread_select(nominations, count)
        return [] if count <= 0
        return nominations if nominations.size <= count

        span = timeline_span(nominations)
        bins = Array.new(count) { [] }
        nominations.each do |nomination|
          position = ((nomination[:seconds].to_f / span) * count).floor
          bins[position.clamp(0, count - 1)] << nomination
        end

        picked = bins.filter_map(&:first)
        picked + (nominations - picked).first(count - picked.size)
      end

      def timeline_span(nominations)
        return duration_s if duration_s.positive?

        (nominations.map { |n| n[:seconds].to_f }.max || 0.0) + 1.0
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
      # Distance is measured from the group's ANCHOR (its first member), not
      # from the running merged timestamp - otherwise each merge shifts the
      # comparison point forward and the effective radius doubles.
      def merge_nearby(candidates)
        anchors = []
        candidates.sort_by(&:seconds).each_with_object([]) do |candidate, result|
          if result.last && (candidate.seconds - anchors.last).abs <= MERGE_TOLERANCE_S
            absorb(result.last, candidate)
          else
            result << candidate
            anchors << candidate.seconds
          end
        end
      end

      def absorb(target, candidate)
        # A transcript timestamp was deliberately snapped to a settled
        # frame, so it wins over a raw peak time (which sits ON the
        # transition we want to avoid photographing).
        if candidate.sources.include?(:transcript) && !target.sources.include?(:transcript)
          target.seconds = candidate.seconds
        end
        target.sources = (target.sources + candidate.sources).uniq
        target.reason ||= candidate.reason
        target.delta_score = [target.delta_score || 0.0, candidate.delta_score || 0.0].max
      end

      # No stretch of the video should be entirely unseen, however quiet.
      def fill_coverage(candidates, curve)
        return candidates unless duration_s.positive? && budget.positive?

        max_gap = coverage_gap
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

      # Over budget, removal is REGION-AWARE rather than globally ranked.
      #
      # A global rank sort always deleted precisely the coverage frames
      # (they rank lowest by construction), and since transcript+delta
      # already sum to the budget, coverage was guaranteed to overflow and
      # then be guaranteed to die - a measured budget of 12 over 600s left
      # the last 540 seconds with no frame at all. So: only remove a
      # candidate whose removal does not open a gap wider than the
      # coverage promise, preferring the weakest in the densest stretch.
      # Budget stays a hard ceiling; when nothing can be removed safely we
      # fall back to the weakest overall.
      def trim(candidates)
        remaining = candidates.sort_by(&:seconds)
        return remaining if remaining.size <= budget

        max_gap = coverage_gap
        remaining.delete(victim(remaining, max_gap)) while remaining.size > budget
        remaining
      end

      def victim(sorted, max_gap)
        safe = sorted.select.with_index do |_candidate, index|
          before = index.zero? ? 0.0 : sorted[index - 1].seconds
          after = index == sorted.size - 1 ? duration_s : sorted[index + 1].seconds
          (after - before) <= max_gap
        end
        (safe.empty? ? sorted : safe).min_by { |c| [rank(c), c.delta_score || 0.0] }
      end

      def coverage_gap
        return Float::INFINITY unless duration_s.positive? && budget.positive?

        (duration_s / budget) * COVERAGE_GAP_FACTOR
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
