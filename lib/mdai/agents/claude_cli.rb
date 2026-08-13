require 'open3'
require_relative 'base'

module Mdai
  module Agents
    # Default agent: headless `claude -p`. Vision is file-based - image
    # paths are appended to the prompt and the Read tool is allowed so the
    # CLI loads them itself. The prompt goes over stdin (transcript slices
    # can exceed ARG_MAX as an argument). Calls are bounded by a timeout so
    # a wedged CLI can never hang the pipeline.
    class ClaudeCli < Base
      DEFAULT_TIMEOUT = 900 # seconds per call; vision calls can be slow
      HEARTBEAT = 60 # progress tick interval so a long call never looks hung

      attr_reader :model, :workspace_dir, :command, :timeout, :heartbeat, :isolated_session

      def initialize(model: nil, workspace_dir: nil, command: 'claude', timeout: DEFAULT_TIMEOUT,
                     heartbeat: HEARTBEAT, isolated_session: false, **_opts)
        super()
        @model = model
        @workspace_dir = workspace_dir
        @command = command
        @timeout = timeout
        @heartbeat = heartbeat
        @isolated_session = isolated_session
      end

      def complete(prompt:, images: [])
        Dependencies.check!(command)
        stdout, stderr, status = run_with_timeout(argv, full_prompt(prompt, images))
        raise AgentError, failure_message(status, stdout, stderr) unless status.success?
        raise AgentError, 'claude CLI returned an empty response' if stdout.strip.empty?

        stdout.strip
      end

      def argv
        argv = [command, '-p', '--output-format', 'text', '--allowedTools', 'Read']
        # Only for concurrent runs: parallel invocations may collide writing
        # shared session state. Deliberately NOT added to the sequential
        # path, which is known to work as-is and must not be perturbed on
        # an unverified hypothesis.
        argv << '--no-session-persistence' if isolated_session
        argv += ['--model', model] if model
        argv += ['--add-dir', workspace_dir] if workspace_dir
        argv
      end

      # The CLI does not always use stderr - reporting only stderr turned a
      # real error into a blank message.
      def failure_message(status, stdout, stderr)
        detail = [stderr.to_s.strip, stdout.to_s.strip].reject(&:empty?).first
        detail = '(no output on stdout or stderr)' if detail.nil? || detail.empty?
        "claude CLI failed (exit #{status.exitstatus}): #{detail}"
      end

      def full_prompt(prompt, images)
        return prompt if images.empty?

        "#{prompt}\n\nRead and analyze these frame images, in this exact " \
          "(chronological) order:\n#{images.join("\n")}"
      end

      private

      # capture3 with a deadline and a heartbeat: emit progress ticks while
      # the child works (a 20-image vision call takes minutes of silence
      # otherwise), and kill it loudly if it exceeds the timeout.
      def run_with_timeout(argv, stdin_data)
        Open3.popen3(*argv) do |stdin, stdout_io, stderr_io, wait_thr|
          writer = Thread.new do
            stdin.write(stdin_data)
            stdin.close
          rescue IOError, Errno::EPIPE
            # child exited or never read stdin - harmless
          end
          out_reader = quiet_reader(stdout_io)
          err_reader = quiet_reader(stderr_io)

          wait_with_heartbeat(wait_thr)

          writer.join
          [out_reader.value, err_reader.value, wait_thr.value]
        end
      end

      # On the kill path popen3's ensure closes the pipes while these are
      # mid-read; report_on_exception=false keeps the deliberate IOError
      # from dumping a spurious backtrace to stderr.
      def quiet_reader(io)
        thread = Thread.new { io.read }
        thread.report_on_exception = false
        thread
      end

      # Wall-clock deadline (not interval counting), so the kill lands on
      # the timeout itself rather than the next heartbeat boundary.
      def wait_with_heartbeat(wait_thr)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        loop do
          remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          if remaining <= 0
            begin
              Process.kill('KILL', wait_thr.pid)
            rescue Errno::ESRCH
              # already gone
            end
            raise AgentError, "claude CLI timed out after #{timeout}s"
          end

          interval = [heartbeat, remaining].min.clamp(0.01, nil)
          break if wait_thr.join(interval)

          elapsed = (timeout - remaining) + interval
          UI.info("agent call still running (#{elapsed.round}s elapsed, timeout #{timeout}s)")
        end
      end
    end
  end
end
