require 'open3'
require_relative 'base'

module Mdai
  module TranscriptSources
    # Subtitles or auto-generated captions for URL sources, via yt-dlp
    # (no video download; --convert-subs needs ffmpeg, which we require
    # anyway).
    class YtDlp < Base
      SUB_LANGS = 'en.*,en'.freeze

      def key
        'ytdlp'
      end

      def available?(source)
        source.url? && Dependencies.available?('yt-dlp')
      end

      def fetch(source, workspace)
        download_subs(source.input, workspace)
        sub_file = Dir.glob(workspace.path('ytsub*.vtt')).min
        return nil unless sub_file

        # Auto-captions arrive as overlapping rolling cues - flatten them.
        transcript = Transcript::Parsers.parse_file(sub_file).dedupe_overlaps
        transcript.empty? ? nil : transcript
      end

      private

      def download_subs(url, workspace)
        argv = ['yt-dlp', '--skip-download', '--write-subs', '--write-auto-subs',
                '--sub-langs', SUB_LANGS, '--convert-subs', 'vtt',
                '-P', workspace.dir, '-o', 'ytsub.%(ext)s', url]
        UI.debug(argv.join(' '))
        _stdout, stderr, status = Open3.capture3(*argv)
        raise CommandError.new(argv.join(' '), stderr) unless status.success?
      end
    end
  end
end
