module Mdai
  module TranscriptSources
    # Contract for tiered transcript sources. available?(source) answers
    # "could this source even apply here"; fetch returns a Transcript or
    # nil when it turns out nothing usable was produced.
    class Base
      def key
        raise NotImplementedError
      end

      def available?(_source)
        raise NotImplementedError
      end

      # → Mdai::Transcript or nil
      def fetch(_source, _workspace)
        raise NotImplementedError
      end
    end
  end
end
