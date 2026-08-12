require 'open3'
require 'json'
require_relative 'errors'

module Mdai
  # Thin ffprobe wrappers. Text-based subtitle codecs are the ones we can
  # extract to SRT/VTT; bitmap subs (PGS/DVD) are not usable as transcripts.
  module Probe
    TEXT_SUBTITLE_CODECS = %w[subrip srt ass ssa webvtt mov_text text].freeze

    module_function

    # The '--' end-of-options marker keeps a leading-dash filename from being
    # parsed as ffprobe flags.
    def duration(path)
      output = run(['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'json', '--', path])
      JSON.parse(output).dig('format', 'duration').to_f
    end

    def dimensions(path)
      output = run(['ffprobe', '-v', 'error', '-select_streams', 'v:0',
                    '-show_entries', 'stream=width,height', '-of', 'json', '--', path])
      stream = JSON.parse(output)['streams']&.first
      stream && [stream['width'], stream['height']]
    end

    # All subtitle streams, in ffmpeg's relative-index order (so the array
    # position is the N in "-map 0:s:N").
    def subtitle_streams(path)
      output = run(['ffprobe', '-v', 'error', '-select_streams', 's',
                    '-show_entries', 'stream=index,codec_name:stream_tags=language',
                    '-of', 'json', '--', path])
      JSON.parse(output)['streams'] || []
    end

    def text_subtitle_index(path)
      subtitle_streams(path).find_index do |stream|
        TEXT_SUBTITLE_CODECS.include?(stream['codec_name'])
      end
    end

    def run(argv)
      UI.debug(argv.join(' '))
      stdout, stderr, status = Open3.capture3(*argv)
      raise CommandError.new(argv.join(' '), stderr) unless status.success?

      stdout
    end
  end
end
