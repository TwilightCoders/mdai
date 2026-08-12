module Mdai
  module Agents
    # Adapter contract: complete(prompt:, images:) -> String. Adapters are
    # transport only - all prompt text comes from Mdai::Prompts. images is
    # an array of local jpeg paths, chronological; each transport attaches
    # them its own way (file paths for the CLI, base64 for the API).
    class Base
      def self.build(name, options = {})
        case name || 'claude-cli'
        when 'claude-cli' then ClaudeCli.new(**options)
        when 'anthropic' then Anthropic.new(**options)
        when 'fake' then Fake.new(**options)
        else
          raise ArgumentError, "Unknown agent #{name.inspect} (use claude-cli/anthropic)"
        end
      end

      def name
        self.class.name.split('::').last
      end

      def complete(prompt:, images: [])
        raise NotImplementedError
      end
    end
  end
end
