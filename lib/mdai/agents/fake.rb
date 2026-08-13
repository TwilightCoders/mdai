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
        @mutex = Mutex.new
      end

      def complete(prompt:, images: [])
        @mutex.synchronize do
          @calls << { prompt: prompt, images: images }
          return @responses.shift if @responses && !@responses.empty?

          "FAKE RESPONSE #{@calls.size}\n**Carry-forward:** fake continuity #{@calls.size}."
        end
      end

      def model
        'fake-model'
      end
    end
  end
end
