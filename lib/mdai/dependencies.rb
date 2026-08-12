require_relative 'errors'

module Mdai
  # Check-only system dependency handling (transcriptor pattern):
  # never installs anything, fails fast with install suggestions.
  module Dependencies
    SUGGESTIONS = {
      'ffmpeg' => 'brew install ffmpeg',
      'ffprobe' => 'brew install ffmpeg',
      'yt-dlp' => 'brew install yt-dlp',
      'claude' => 'https://claude.com/claude-code'
    }.freeze

    module_function

    def available?(command)
      system('which', command, out: File::NULL, err: File::NULL)
    end

    def check!(*commands)
      missing = commands.flatten.reject { |command| available?(command) }
      return if missing.empty?

      lines = missing.map do |command|
        suggestion = SUGGESTIONS[command]
        "  - #{command}#{" (#{suggestion})" if suggestion}"
      end
      raise DependencyError, "Missing required dependencies:\n#{lines.join("\n")}"
    end
  end
end
