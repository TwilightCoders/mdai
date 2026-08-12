require_relative 'base'

module Mdai
  module Agents
    # Test double: records every call, plays back queued responses (or a
    # deterministic canned one). Keeps pipeline specs offline.
    class Fake < Base
      attr_reader :calls

      # **_opts swallows the uniform factory kwargs (model:, workspace_dir:).
      def initialize(responses: nil, **_opts)
        super()
        @calls = []
        @responses = responses&.dup
      end

      def complete(prompt:, images: [])
        @calls << { prompt: prompt, images: images }
        return @responses.shift if @responses && !@responses.empty?

        "FAKE RESPONSE #{@calls.size}\n**Carry-forward:** fake continuity #{@calls.size}."
      end

      def model
        'fake-model'
      end
    end
  end
end
