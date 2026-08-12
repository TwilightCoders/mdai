module Mdai
  # Plain $stderr progress shim. Final output path goes to $stdout (in the
  # CLI), so everything here stays on stderr and piping works.
  module UI
    class << self
      attr_writer :level

      def level
        @level ||= :normal
      end

      def step(message)
        emit("==> #{message}") unless quiet?
      end

      def info(message)
        emit("    #{message}") unless quiet?
      end

      def debug(message)
        emit("    $ #{message}") if verbose?
      end

      def warn(message)
        emit("WARNING: #{message}")
      end

      def error(message)
        emit("ERROR: #{message}")
      end

      def quiet?
        level == :quiet
      end

      def verbose?
        level == :verbose
      end

      private

      def emit(line)
        # NOT Kernel#warn - that would resolve to UI.warn here and recurse.
        $stderr.puts(line) # rubocop:disable Style/StderrPuts
      end
    end
  end
end
