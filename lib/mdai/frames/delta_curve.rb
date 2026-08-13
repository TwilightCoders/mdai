require 'open3'
require 'json'

module Mdai
  module Frames
    # Pass 1: a continuous visual-change curve for the whole video.
    #
    # Binary cut detection is the wrong instrument for unedited content.
    # Measured on a 5-minute screencast: 9,080 frames, peak scene score
    # 1.34, where a genuine hard cut scores ~27. No absolute threshold
    # fires, yet the signal spans a 100x range with clear local peaks at
    # the real visual events. So we keep the whole curve and pick peaks
    # RELATIVE to their local baseline.
    #
    # Scanning is cheap: downscaled at 2fps, a 5-minute video takes ~0.6s.
    class DeltaCurve
      Sample = Struct.new(:t, :score, keyword_init: true)

      # "[Parsed_scdet_1 @ 0x..] lavfi.scd.score: 1.444, lavfi.scd.time: 0.5"
      SCORE_LINE = /lavfi\.scd\.score:\s*([\d.]+),\s*lavfi\.scd\.time:\s*([\d.]+)/

      DEFAULT_FPS = 2
      DEFAULT_WIDTH = 160

      attr_reader :samples

      def initialize(samples = [])
        @samples = samples.sort_by(&:t)
      end

      class << self
        def scan(video_path, fps: DEFAULT_FPS, width: DEFAULT_WIDTH)
          Dependencies.check!('ffmpeg')
          argv = ['ffmpeg', '-hide_banner', '-nostats', '-i', video_path,
                  '-vf', "fps=#{fps},scale=#{width}:-2,scdet=threshold=0", '-f', 'null', '-']
          UI.debug(argv.join(' '))
          _stdout, stderr, status = Open3.capture3(*argv)
          raise CommandError.new(argv.join(' '), stderr) unless status.success?

          new(parse_scores(stderr))
        end

        # Pure - unit tested without ffmpeg.
        def parse_scores(stderr)
          stderr.scan(SCORE_LINE).map do |(score, time)|
            Sample.new(t: time.to_f, score: score.to_f)
          end
        end

        def from_json(data)
          new(Array(data).map { |h| Sample.new(t: h['t'].to_f, score: h['score'].to_f) })
        end
      end

      def to_json_data
        samples.map { |s| { 't' => s.t, 'score' => s.score } }
      end

      def empty?
        samples.empty?
      end

      def size
        samples.size
      end

      def duration_s
        samples.last&.t || 0.0
      end

      # The N most prominent local maxima, spread across the timeline by
      # non-maximum suppression so one busy passage cannot eat the budget.
      # Prominence is measured against a LOCAL baseline, so a video whose
      # absolute deltas never cross any cut threshold still yields its
      # real visual events.
      def peaks(count:, min_separation_s: nil)
        return [] if empty? || count <= 0

        separation = min_separation_s || default_separation(count)
        selected = []
        ranked_maxima.each do |sample|
          break if selected.size >= count
          next if selected.any? { |chosen| (chosen.t - sample.t).abs < separation }

          selected << sample
        end
        selected.sort_by(&:t)
      end

      # Nearest visually SETTLED moment to t: the lowest-delta sample in a
      # window around it. A transcript cue at 4:57 should not grab a
      # motion-blurred frame mid-transition.
      def settled_near(time, window_s: 3.0)
        return time if empty?

        nearby = samples.select { |s| (s.t - time).abs <= window_s }
        return time if nearby.empty?

        # Prefer settled, and among equally settled prefer closest in time.
        nearby.min_by { |s| [s.score, (s.t - time).abs] }.t
      end

      def score_at(time)
        return 0.0 if empty?

        samples.min_by { |s| (s.t - time).abs }.score
      end

      # Total visual change in a window - the information-density signal
      # used to allocate frame budget.
      def energy_between(start_s, end_s)
        samples.select { |s| s.t >= start_s && s.t < end_s }.sum(&:score)
      end

      private

      def default_separation(count)
        return 0.0 unless duration_s.positive?

        # Aim for spread without forbidding genuine clusters.
        (duration_s / (count * 2.0))
      end

      def ranked_maxima
        maxima.sort_by { |sample| -prominence(sample) }
      end

      def maxima
        return samples if samples.size < 3

        samples.each_with_index.filter_map do |sample, index|
          prev_s = samples[index - 1] if index.positive?
          next_s = samples[index + 1]
          next unless prev_s && next_s
          next unless sample.score >= prev_s.score && sample.score > next_s.score

          sample
        end
      end

      # Height above the local baseline (median of a surrounding window),
      # which is what makes peak-picking scale-free.
      def prominence(sample, window_s: 15.0)
        window = samples.select { |s| (s.t - sample.t).abs <= window_s }
        return sample.score if window.empty?

        sample.score - median(window.map(&:score))
      end

      def median(values)
        sorted = values.sort
        mid = sorted.size / 2
        sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0
      end
    end
  end
end
