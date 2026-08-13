require 'optparse'

module Mdai
  # mdai <url|file> [flags] | mdai version | mdai deps
  class CLI
    AGENTS = %w[claude-cli anthropic].freeze
    FRAME_STRATEGIES = %w[auto fusion transcript scene].freeze
    POSITIVE_FLAGS = %i[interval max_frames chunk_frames chunk_window agent_timeout concurrency
                        max_output_tokens single_pass_max_frames].freeze

    def initialize(argv)
      @argv = argv
    end

    def run
      command, input, options = parse(@argv)
      case command
      when :version then puts "mdai #{VERSION}"
      when :deps then print_deps
      when :help then puts help_text
      when :inspect then print_inspect(input, options)
      when :run then run_pipeline(input, options)
      end
      0
    rescue OptionParser::ParseError, ArgumentError, Mdai::Error => e
      UI.error(e.message)
      exit 1
    end

    # → [command, input, options] - pure given argv; unit tested directly.
    def parse(argv)
      options = {}
      rest = parser(options).parse(argv.dup)
      return [:help, nil, options] if options[:help]

      command_word = rest.first
      case command_word
      when nil, 'help' then [:help, nil, options]
      when 'version' then [:version, nil, options]
      when 'deps' then [:deps, nil, options]
      when 'inspect'
        unless rest[1]
          raise ArgumentError, 'inspect needs an input: mdai inspect <url|file> ' \
                               "(to process a file literally named 'inspect', use ./inspect)"
        end

        [:inspect, rest[1], options]
      else
        validate!(options)
        [:run, command_word, options]
      end
    end

    def help_text
      parser({}).to_s
    end

    private

    def parser(options)
      OptionParser.new do |opts|
        opts.banner = <<~BANNER
          mdai #{VERSION} - Markdown for AI: turn a movie into one dense, agent-friendly markdown brief.

          Usage: mdai <url|file> [options]
                 mdai inspect <url|file>   show cached workspace artifacts + chunk plan
                 mdai deps                 dependency doctor
                 mdai version

          Options:
        BANNER

        opts.on('-o', '--output PATH', 'Final markdown path (default: ./<slug>.md)') { |v| options[:output] = v }
        opts.on('--agent NAME', "Agent backend: #{AGENTS.join(', ')} (default: claude-cli)") do |v|
          options[:agent] = v
        end
        opts.on('--model NAME', 'Model passed through to the agent') { |v| options[:model] = v }
        opts.on('--max-output-tokens N', Integer,
                'Output ceiling per agent call, anthropic agent (default: 16000)') do |v|
          options[:max_output_tokens] = v
        end
        opts.on('--agent-timeout N', Integer, 'Seconds before an agent call is killed (default: 900)') do |v|
          options[:agent_timeout] = v
        end
        opts.on('--transcript MODE', 'auto|embedded|ytdlp|whisper (default: auto)') { |v| options[:transcript] = v }
        opts.on('--whisper-model NAME', 'Whisper model for the transcriptor backend (default: small)') do |v|
          options[:whisper_model] = v
        end
        opts.on('--frames-only', 'Skip the transcript entirely; describe frames only') do
          options[:frames_only] = true
        end
        opts.on('--frame-strategy MODE',
                'auto/fusion (delta curve + transcript cues), transcript, or scene (default: auto)') do |v|
          options[:frame_strategy] = v
        end
        opts.on('--concurrency N', Integer,
                'Describe N chunks at a time; >1 trades carry-forward for speed (default: 1)') do |v|
          options[:concurrency] = v
        end
        opts.on('--keep-duplicates', 'Skip perceptual dedup of near-identical frames') do
          options[:keep_duplicates] = true
        end
        opts.on('--scene-threshold T', Float, 'Scene-change sensitivity (default: 0.4)') do |v|
          options[:scene_threshold] = v
        end
        opts.on('--interval N', Integer, 'Force one frame every N seconds instead of scene-detect') do |v|
          options[:interval] = v
        end
        opts.on('--max-frames N', Integer, 'Cap on extracted frames (default: 150)') { |v| options[:max_frames] = v }
        opts.on('--chunk-frames N', Integer,
                'Max frames per agent call when chunking (default: 20)') do |v|
          options[:chunk_frames] = v
        end
        opts.on('--single-pass', 'Always describe the whole movie in one call') do
          options[:single_pass] = :always
        end
        opts.on('--no-single-pass', 'Always chunk, even when it would fit in one call') do
          options[:single_pass] = :never
        end
        opts.on('--single-pass-max-frames N', Integer,
                "Fit threshold for one-call mode (default: #{Pipeline::SINGLE_PASS_MAX_FRAMES})") do |v|
          options[:single_pass_max_frames] = v
        end
        opts.on('--chunk-window N', Integer, 'Max seconds per timeline chunk (default: 600)') do |v|
          options[:chunk_window] = v
        end
        opts.on('--prepare-only', 'Stop before the vision calls; write prompts + chunk plan for review') do
          options[:prepare_only] = true
        end
        opts.on('--workdir PATH', 'Workspace/cache dir (default: ~/.cache/mdai/<id>)') { |v| options[:workdir] = v }
        opts.on('--force', 'Redo all cached stages') { options[:force] = true }
        opts.on('--verbose', 'Show sub-commands as they run') { options[:verbose] = true }
        opts.on('--quiet', 'Errors only') { options[:quiet] = true }
        opts.on('-h', '--help', 'Show this help') { options[:help] = true }
      end
    end

    def validate!(options)
      if options[:agent] && !AGENTS.include?(options[:agent])
        raise ArgumentError, "Unknown agent #{options[:agent].inspect} (use #{AGENTS.join('/')})"
      end

      if options[:transcript] && !TranscriptSources::Resolver::STRATEGIES.include?(options[:transcript])
        raise ArgumentError, "Unknown transcript mode #{options[:transcript].inspect} " \
                             "(use #{TranscriptSources::Resolver::STRATEGIES.join('/')})"
      end

      if options[:frame_strategy] && !FRAME_STRATEGIES.include?(options[:frame_strategy])
        raise ArgumentError, "Unknown frame strategy #{options[:frame_strategy].inspect} " \
                             "(use #{FRAME_STRATEGIES.join('/')})"
      end

      raise ArgumentError, '--verbose and --quiet are mutually exclusive' if options[:verbose] && options[:quiet]

      POSITIVE_FLAGS.each do |flag|
        raise ArgumentError, "--#{flag.to_s.tr('_', '-')} must be positive" if options[flag]&.<=(0)
      end
    end

    def run_pipeline(input, options)
      UI.level = if options[:verbose]
                   :verbose
                 else
                   (options[:quiet] ? :quiet : :normal)
                 end
      output = Pipeline.new(input, options).run
      # Path on stdout so `mdai x | pbcopy`-style piping works.
      puts output
    end

    # Workspace status table: which stage artifacts exist, what they
    # contain, and the chunk plan - the manual review/tuning entry point.
    # Read-only (never creates the workspace) and tolerant of partial or
    # corrupt artifacts left by a killed run.
    def print_inspect(input, options)
      source = Source.new(input)
      workspace = Workspace.new(source, workdir: options[:workdir], create: false)
      unless File.directory?(workspace.dir)
        puts "No mdai workspace exists yet for this input (would be: #{workspace.dir})"
        return
      end

      puts "mdai workspace: #{workspace.dir}"
      puts inspect_line('meta', meta_status(workspace))
      puts inspect_line('video', video_status(workspace, source))
      puts inspect_line('transcript', transcript_status(workspace))
      puts inspect_line('frames', frames_status(workspace))
      puts inspect_line('prompts', count_status(Dir.glob(File.join(workspace.prompts_dir, '*.txt')).size, 'file'))
      puts inspect_line('summaries', count_status(Dir.glob(File.join(workspace.summaries_dir, 'chunk_*.md')).size,
                                                  'chunk summary'))
      puts inspect_line('synthesis', workspace.exist?('synthesis.md') ? 'present (synthesis.md)' : 'missing')
      print_chunk_plan(workspace)
    end

    def inspect_line(label, status)
      "  #{label.ljust(11)} #{status}"
    end

    # nil (not an exception) for missing or half-written JSON artifacts.
    def safe_json(workspace, name)
      return nil unless workspace.exist?(name)

      JSON.parse(workspace.read(name))
    rescue JSON::ParserError
      nil
    end

    def meta_status(workspace)
      return 'missing (not acquired)' unless workspace.exist?('meta.json')

      meta = safe_json(workspace, 'meta.json')
      return 'corrupt (meta.json failed to parse - likely a killed run; use --force)' unless meta

      "title #{meta['title'].inspect}, duration #{Clock.hhmmss(meta['duration_s'] || 0)}"
    end

    def video_status(workspace, source)
      return "local file #{source.input}" if source.file?

      video = Dir.glob(workspace.path('video.*')).first
      video ? "#{File.basename(video)} (#{(File.size(video) / 1_048_576.0).round(1)} MB)" : 'missing (not downloaded)'
    end

    def transcript_status(workspace)
      if workspace.exist?('transcript.json')
        data = safe_json(workspace, 'transcript.json')
        return 'corrupt (transcript.json failed to parse)' unless data

        "#{data['source']}, #{data['segments'].size} segments (transcript.json)"
      elsif workspace.exist?('transcript.none')
        'none available (transcript.none)'
      else
        'missing (not resolved)'
      end
    end

    def frames_status(workspace)
      index = safe_json(workspace, File.join('frames', 'index.json'))
      return 'missing (not extracted)' unless workspace.exist?(File.join('frames', 'index.json'))
      return 'corrupt (frames/index.json failed to parse)' unless index

      "#{index.size} frames (frames/index.json)"
    end

    def count_status(count, noun)
      count.positive? ? "#{count} #{noun}#{'s' if count != 1}" : 'none'
    end

    def print_chunk_plan(workspace)
      plan = safe_json(workspace, 'chunks.json')
      return unless plan

      puts "  chunk plan  #{plan['chunks'].size} chunk(s) " \
           "(window #{plan['chunk_window']}s / #{plan['chunk_frames']} frames, " \
           "transcript: #{plan['transcript_source']})"
      stale = stale_summaries?(workspace, plan)
      plan['chunks'].each do |chunk|
        summary = File.join(workspace.summaries_dir, format('chunk_%02d.md', chunk['index']))
        state = if File.exist?(summary)
                  stale ? 'stale - from an older chunking' : 'done'
                else
                  'pending'
                end
        puts "    chunk #{chunk['index']}  #{chunk['window']}  " \
             "#{chunk['frames']} frames, #{chunk['segments']} segments  [#{state}]"
      end
    end

    # Summaries are stale when the recorded describe config used a
    # different windowing than the current chunk plan - they describe
    # different time ranges and will be swept on the next real run.
    def stale_summaries?(workspace, plan)
      describe = safe_json(workspace, File.join('config', 'describe.json'))
      return false unless describe

      describe['chunk_window'] != plan['chunk_window'] || describe['chunk_frames'] != plan['chunk_frames']
    end

    def print_deps
      tools = [
        ['ffmpeg', Dependencies.available?('ffmpeg'), 'required - frame extraction, subtitle handling'],
        ['ffprobe', Dependencies.available?('ffprobe'), 'required - media probing'],
        ['yt-dlp', Dependencies.available?('yt-dlp'), 'URL sources and their captions'],
        ['claude', Dependencies.available?('claude'), 'claude-cli agent (default)']
      ]
      # Headless `claude -p` authenticates separately from an interactive
      # session, so "the binary exists" is not the same as "it can run".
      tools << ['CLAUDE_CODE_OAUTH_TOKEN', !ENV['CLAUDE_CODE_OAUTH_TOKEN'].to_s.empty?,
                'headless claude auth (run: claude setup-token)']
      tools << ['ANTHROPIC_API_KEY', !ENV['ANTHROPIC_API_KEY'].to_s.empty?, 'anthropic agent']
      tools << ['transcriptor', !defined?(::Transcriptor).nil?, 'whisper transcript fallback (optional gem)']

      puts 'mdai dependency doctor:'
      width = tools.map { |name, _, _| name.length }.max
      tools.each do |name, present, role|
        mark = present ? '+' : 'x'
        hint = !present && Dependencies::SUGGESTIONS[name] ? " -> #{Dependencies::SUGGESTIONS[name]}" : ''
        puts "  [#{mark}] #{name.ljust(width)}  #{role}#{hint}"
      end
    end
  end
end
