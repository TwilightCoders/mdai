module Mdai
  class Error < StandardError; end

  # A required system dependency (ffmpeg, yt-dlp, claude, ...) is missing.
  class DependencyError < Error; end

  # No transcript could be produced and one was explicitly demanded.
  class TranscriptUnavailableError < Error; end

  # An agent backend failed (nonzero exit, API error, exhausted retries).
  class AgentError < Error; end

  # A shell command failed; carries the captured stderr.
  class CommandError < Error
    attr_reader :command, :stderr

    def initialize(command, stderr = nil)
      @command = command
      @stderr = stderr
      super("Command failed: #{command}#{"\n#{stderr}" if stderr && !stderr.empty?}")
    end
  end
end
