require 'open3'
require_relative 'base'

module Mdai
  module TranscriptSources
    # Subtitle track already inside the file: ffprobe finds a text-based
    # stream, ffmpeg extracts it to SRT, the parser normalizes it.
    class Embedded < Base
      def key
        'embedded'
      end

      def available?(source)
        source.file? && Dependencies.available?('ffprobe') && Dependencies.available?('ffmpeg')
      end

      def fetch(source, workspace)
        stream_index = Probe.text_subtitle_index(source.input)
        return nil unless stream_index

        out_path = workspace.path('embedded.srt')
        extract(source.input, stream_index, out_path)
        return nil unless File.exist?(out_path) && !File.empty?(out_path)

        transcript = Transcript::Parsers.parse_file(out_path)
        transcript.empty? ? nil : transcript
      end

      private

      def extract(input, stream_index, out_path)
        argv = ['ffmpeg', '-hide_banner', '-y', '-v', 'error', '-i', input,
                '-map', "0:s:#{stream_index}", '-c:s', 'srt', out_path]
        UI.debug(argv.join(' '))
        _stdout, stderr, status = Open3.capture3(*argv)
        raise CommandError.new(argv.join(' '), stderr) unless status.success?
      end
    end
  end
end
