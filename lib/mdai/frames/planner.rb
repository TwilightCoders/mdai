require 'json'

module Mdai
  module Frames
    # The first half of the two-pass frame strategy: a text-only agent call
    # reads the transcript and nominates the timestamps worth seeing. The
    # parse is deliberately forgiving (models wrap JSON in prose/fences) but
    # the output is strictly validated: numeric, in-range, deduped, capped.
    class Planner
      def initialize(agent:, max_frames: Extractor::DEFAULT_MAX_FRAMES)
        @agent = agent
        @max_frames = max_frames
      end

      # → [{seconds:, reason:}, ...] sorted by time; [] when planning fails
      # (callers fall back to standard extraction).
      def plan(transcript, duration_s)
        prompt = Prompts.plan_frames(transcript, duration_s, @max_frames)
        response = @agent.complete(prompt: prompt, images: [])
        parse_plan(response, duration_s)
      rescue AgentError => e
        UI.warn("Frame planning failed (#{e.message.lines.first&.strip}); falling back")
        []
      end

      # Pure - unit tested.
      def parse_plan(text, duration_s)
        json = text[/\{.*\}|\[.*\]/m]
        data = json && safe_json(json)
        return [] unless data

        entries = data.is_a?(Hash) ? data['timestamps'] : data
        normalize(Array(entries), duration_s)
      end

      private

      def safe_json(str)
        JSON.parse(str)
      rescue JSON::ParserError
        nil
      end

      def normalize(entries, duration_s)
        cleaned = entries.filter_map do |entry|
          seconds, reason = entry.is_a?(Hash) ? [entry['seconds'], entry['reason']] : [entry, nil]
          seconds = Float(seconds, exception: false)
          next unless seconds
          next if seconds.negative? || (duration_s&.positive? && seconds > duration_s)

          { seconds: seconds, reason: reason }
        end
        cleaned.uniq { |e| e[:seconds] }.sort_by { |e| e[:seconds] }.first(@max_frames)
      end
    end
  end
end
