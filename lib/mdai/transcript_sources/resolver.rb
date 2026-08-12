require_relative 'embedded'
require_relative 'yt_dlp'
require_relative 'whisper'

module Mdai
  module TranscriptSources
    # Tiered resolution: cheapest source first, whisper last. 'auto' walks
    # the tiers and tolerates failure; an explicit strategy demands its
    # source produce a transcript or raises.
    module Resolver
      STRATEGIES = %w[auto embedded ytdlp whisper].freeze

      module_function

      def sources(whisper_model: Whisper::DEFAULT_MODEL)
        [Embedded.new, YtDlp.new, Whisper.new(model: whisper_model)]
      end

      # → [Transcript or nil, source_key]
      def resolve(source, workspace, strategy: 'auto', whisper_model: Whisper::DEFAULT_MODEL)
        unless STRATEGIES.include?(strategy)
          raise ArgumentError, "Unknown transcript strategy #{strategy.inspect} (use #{STRATEGIES.join('/')})"
        end

        candidates = sources(whisper_model: whisper_model)
        if strategy == 'auto'
          resolve_auto(candidates, source, workspace)
        else
          resolve_explicit(candidates.find { |c| c.key == strategy }, source, workspace)
        end
      end

      def resolve_auto(candidates, source, workspace)
        candidates.each do |candidate|
          next unless candidate.available?(source)

          UI.info("Trying transcript source: #{candidate.key}")
          begin
            transcript = candidate.fetch(source, workspace)
          rescue StandardError => e
            # Backends raise their own error types (transcriptor raises
            # RuntimeError); in auto mode any failure just means "next tier".
            UI.warn("Transcript source #{candidate.key} failed: #{e.message.lines.first&.strip}")
            next
          end
          return [transcript, candidate.key] if transcript && !transcript.empty?
        end
        [nil, 'none']
      end

      def resolve_explicit(candidate, source, workspace)
        unless candidate.available?(source)
          raise TranscriptUnavailableError,
                "Transcript source '#{candidate.key}' is not available for this input " \
                '(missing tool, wrong input type, or transcriptor not installed)'
        end

        transcript = candidate.fetch(source, workspace)
        if transcript.nil? || transcript.empty?
          raise TranscriptUnavailableError, "Transcript source '#{candidate.key}' produced no transcript"
        end

        [transcript, candidate.key]
      end
    end
  end
end
