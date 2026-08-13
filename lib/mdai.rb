require 'pathname'

require_relative 'mdai/version'
require_relative 'mdai/errors'
require_relative 'mdai/clock'
require_relative 'mdai/ui'
require_relative 'mdai/dependencies'
require_relative 'mdai/transcript'
require_relative 'mdai/transcript/parsers'
require_relative 'mdai/metadata'
require_relative 'mdai/chunk'
require_relative 'mdai/chunker'
require_relative 'mdai/prompts'
require_relative 'mdai/renderer'
require_relative 'mdai/probe'
require_relative 'mdai/source'
require_relative 'mdai/workspace'
require_relative 'mdai/frames/frame'
require_relative 'mdai/frames/extractor'
require_relative 'mdai/frames/planner'
require_relative 'mdai/frames/delta_curve'
require_relative 'mdai/frames/fusion_planner'
require_relative 'mdai/frames/fingerprint'
require_relative 'mdai/transcript_sources/base'
require_relative 'mdai/transcript_sources/embedded'
require_relative 'mdai/transcript_sources/yt_dlp'
require_relative 'mdai/transcript_sources/whisper'
require_relative 'mdai/transcript_sources/resolver'
require_relative 'mdai/agents/base'
require_relative 'mdai/agents/fake'
require_relative 'mdai/agents/claude_cli'
require_relative 'mdai/agents/anthropic'
require_relative 'mdai/pipeline'
require_relative 'mdai/cli'

# Optional whisper backend (unpublished sibling gem); mdai degrades
# gracefully to embedded/yt-dlp transcript sources without it.
begin
  require 'transcriptor'
rescue LoadError
  # transcriptor not installed - whisper transcript source unavailable
end

module Mdai
  def self.root(*args)
    (@root ||= Pathname.new(File.expand_path('../', __dir__))).join(*args)
  end
end
