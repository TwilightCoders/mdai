require 'fileutils'
require_relative 'base'

module Mdai
  module TranscriptSources
    # Local whisper transcription via the optional transcriptor gem
    # (soft-required in lib/mdai.rb). transcriptor manages its own
    # projects/ directory; we copy its artifact into our workspace and
    # parse from there. Diarization runs only when HUGGING_FACE_TOKEN
    # is present.
    class Whisper < Base
      DEFAULT_MODEL = 'small'.freeze

      def initialize(model: DEFAULT_MODEL, hf_token: ENV.fetch('HUGGING_FACE_TOKEN', nil))
        super()
        @model = model
        @hf_token = hf_token
      end

      def key
        'whisper'
      end

      def available?(_source)
        defined?(::Transcriptor) ? true : false
      end

      def fetch(source, workspace)
        unless available?(source)
          raise TranscriptUnavailableError,
                'whisper transcript source requires the transcriptor gem ' \
                '(https://github.com/TwilightCoders/transcriptor)'
        end

        artifact = transcribe(source)
        return nil unless artifact && File.exist?(artifact)

        local = workspace.path("whisper#{File.extname(artifact)}")
        FileUtils.cp(artifact, local)
        transcript = Transcript::Parsers.parse_file(local)
        transcript.empty? ? nil : transcript
      end

      private

      def transcribe(source)
        project = ::Transcriptor::Project.new(source.input)
        ::Transcriptor::Processor.prepare_audio(source.input, project)
        vtt_path = ::Transcriptor::Whisper.transcribe_for_diarization(project, @model)
        return vtt_path unless @hf_token

        diarize(project, vtt_path)
      end

      def diarize(project, vtt_path)
        speaker_file = ::Transcriptor::Diarizer.run_diarization(project, @hf_token)
        merged = File.join(project.dir, 'mdai_merged.txt')
        ::Transcriptor::Merger.merge(speaker_file, vtt_path, merged)
        merged
      rescue StandardError => e
        UI.warn("Diarization failed (#{e.message}); using undiarized transcript")
        vtt_path
      end
    end
  end
end
