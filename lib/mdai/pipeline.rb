require 'json'
require 'time'
require 'open3'
require 'digest'

module Mdai
  # The orchestrator: acquire -> transcript -> frames -> chunk -> describe
  # (map) -> synthesize (reduce) -> render. Every expensive stage is
  # idempotent against the workspace: its artifact is the sentinel AND its
  # recorded config must match the current options - so changing --model,
  # --max-frames, --transcript etc. re-runs exactly the affected stages.
  # force: true redoes everything.
  class Pipeline
    # Map/reduce exists to bound attention and to make long runs resumable.
    # Neither applies to a short movie: 30 frames plus a transcript is a
    # fraction of the context window, and splitting it forces every
    # cross-cutting observation through a per-chunk summary before the
    # document is written. When it all fits, one call sees everything.
    SINGLE_PASS_MAX_FRAMES = 40

    # Frame budget scales with duration, but SUB-linearly: a two-hour film
    # does not need twenty-four times the frames of a five-minute clip.
    # Square-root scaling grows coverage while letting density fall, which
    # is how a viewer actually skims longer material.
    #   1 min -> 13    5 min -> 30    15 min -> 52
    #  30 min -> 73   60 min -> 104   2 hr  -> 147
    BASE_FRAMES = 30
    BASE_DURATION_S = 300.0
    MIN_FRAMES = 12
    MAX_FRAMES = 150

    attr_reader :source, :workspace, :agent

    def initialize(input, options = {}, agent: nil, extractor: nil)
      @options = options
      @source = Source.new(input)
      raise Error, "Input not found: #{input}" unless @source.exist?

      @workspace = Workspace.new(@source, workdir: options[:workdir])
      @agent = agent || Agents::Base.build(options[:agent], **agent_options)
      # Built lazily: the frame budget is sensed from the video's duration,
      # which is not known until the acquire stage has run.
      @extractor = extractor
    end

    # → path of the final markdown document (or the workspace dir when
    # --prepare-only stops before any agent call)
    def run
      meta = acquire
      transcript, transcript_source = transcript_stage
      frames = frames_stage(meta, transcript)
      chunks = Chunker.chunk(transcript, frames,
                             window_seconds: chunk_window, frames_per_window: chunk_frames)
      persist_chunk_plan(chunks, transcript_source)
      return prepare_only(chunks) if @options[:prepare_only]

      metadata = build_metadata(meta, transcript_source, frames.size)
      body = if single_pass?(frames)
               single_pass_stage(frames, transcript, metadata)
             else
               synthesize_stage(describe_stage(chunks, transcript_source), metadata)
             end
      render_stage(metadata, body, transcript)
    end

    private

    def force?
      !!@options[:force]
    end

    # -- stage 1: acquire ---------------------------------------------------

    def acquire
      return JSON.parse(workspace.read('meta.json')) if !force? && workspace.exist?('meta.json')

      UI.step("Acquiring #{source.input}")
      video_path = source.url? ? download_video : source.input
      meta = {
        'title' => (source.url? && source.remote_title) || source.title,
        'video_path' => video_path,
        'duration_s' => Probe.duration(video_path)
      }
      workspace.write('meta.json', JSON.pretty_generate(meta))
      meta
    end

    def download_video
      existing = Dir.glob(workspace.path('video.*')).first
      return existing if existing && !force?

      Dependencies.check!('yt-dlp')
      UI.info('Downloading video (yt-dlp, capped at 720p)')
      run_command(['yt-dlp', '-S', 'res:720', '-P', workspace.dir, '-o', 'video.%(ext)s', source.input])
      Dir.glob(workspace.path('video.*')).first or raise Error, 'yt-dlp produced no video file'
    end

    # -- stage 2: transcript ------------------------------------------------

    def transcript_stage
      return [nil, 'none'] if @options[:frames_only]

      config = transcript_config
      if !force? && workspace.stage_fresh?('transcript', config)
        return load_transcript if workspace.exist?('transcript.json')
        return [nil, 'none'] if workspace.exist?('transcript.none')
      end

      UI.step('Resolving transcript')
      transcript, key = TranscriptSources::Resolver.resolve(
        source, workspace,
        strategy: config[:strategy],
        whisper_model: config[:whisper_model]
      )
      persist_transcript(transcript, key)
      workspace.record_stage('transcript', config)
      UI.info(transcript ? "Transcript: #{key} (#{transcript.size} segments)" : 'No transcript available')
      [transcript, key]
    end

    def persist_transcript(transcript, key)
      if transcript
        data = {
          'source' => key,
          'segments' => transcript.segments.map do |segment|
            { 'start_s' => segment.start_s, 'end_s' => segment.end_s,
              'text' => segment.text, 'speaker' => segment.speaker }
          end
        }
        workspace.write('transcript.json', JSON.pretty_generate(data))
      else
        workspace.write('transcript.none', '')
      end
    end

    def load_transcript
      data = JSON.parse(workspace.read('transcript.json'))
      segments = data['segments'].map do |hash|
        Transcript::Segment.new(start_s: hash['start_s'], end_s: hash['end_s'],
                                text: hash['text'], speaker: hash['speaker'])
      end
      [Transcript.new(segments), data['source']]
    end

    # -- stage 3: frames ----------------------------------------------------

    def frames_stage(meta, transcript)
      @extractor ||= build_extractor(meta['duration_s'])
      strategy = frame_strategy(transcript)
      config = frames_config(strategy, meta['duration_s'])
      cached = cached_frames(config)
      return cached if cached

      workspace.sweep_frames!
      announce_extraction(strategy, meta['duration_s'])
      frames = extract_frames(strategy, meta, transcript)
      workspace.record_stage('frames', config)
      UI.info("#{frames.size} frames")
      frames
    end

    def cached_frames(config)
      index_path = File.join(workspace.frames_dir, 'index.json')
      return nil if force? || !workspace.stage_fresh?('frames', config) || !File.exist?(index_path)

      JSON.parse(File.read(index_path)).map do |hash|
        Frames::Frame.new(path: hash['path'], seconds: hash['seconds'], provenance: hash['provenance'])
      end
    end

    def announce_extraction(strategy, duration_s)
      budget = frame_budget(duration_s)
      sensed = @options[:max_frames] ? '' : " sensed from #{Clock.hhmmss(duration_s || 0)} of video"
      UI.step("Extracting frames (#{strategy}, budget #{budget}#{sensed})")
    end

    def frame_strategy(transcript)
      strategy = @options[:frame_strategy] || 'auto'
      if strategy == 'transcript' && (transcript.nil? || transcript.empty?)
        UI.warn('No transcript available to guide frame selection; falling back to visual deltas')
        return 'auto'
      end
      strategy
    end

    def extract_frames(strategy, meta, transcript)
      frames = case strategy
               when 'scene' then []                                    # force the legacy path
               when 'transcript' then fused_frames(meta, transcript, delta: false)
               else fused_frames(meta, transcript, delta: true)        # auto/fusion
               end
      return frames unless frames.empty?

      UI.warn('Frame planning produced nothing; falling back to scene detection') unless strategy == 'scene'
      @extractor.extract(meta['video_path'], workspace.frames_dir, meta['duration_s'])
    end

    # The conjoined strategy: a whole-video visual delta curve (cheap, no
    # LLM) fused with transcript salience cues (one text-only agent call),
    # snapped to settled frames, budgeted by information density, and
    # perceptually deduped.
    def fused_frames(meta, transcript, delta:)
      curve = delta ? delta_curve(meta) : nil
      nominations = transcript_nominations(meta, transcript)
      return [] if curve.nil? && nominations.empty?

      budget = frame_budget(meta['duration_s'])
      candidates = Frames::FusionPlanner.new(budget: budget, duration_s: meta['duration_s'])
                                        .plan(delta_curve: curve, nominations: nominations)
      return [] if candidates.empty?

      UI.info("Planned #{candidates.size} frames (#{plan_breakdown(candidates)})")
      persist_frame_plan(candidates)
      dedupe_frames(@extractor.extract_at(meta['video_path'], workspace.frames_dir, candidates))
    end

    # Pass 1 - cached because it is a pure function of the video.
    def delta_curve(meta)
      cached = File.join(workspace.frames_dir, 'delta_curve.json')
      if !force? && File.exist?(cached)
        begin
          return Frames::DeltaCurve.from_json(JSON.parse(File.read(cached)))
        rescue JSON::ParserError
          # Half-written by a killed run - rescan rather than crash.
          UI.warn('Cached delta curve is unreadable; rescanning')
        end
      end

      UI.info('Scanning visual delta across the whole video')
      curve = Frames::DeltaCurve.scan(meta['video_path'])
      File.write(cached, JSON.generate(curve.to_json_data))
      UI.info("Delta curve: #{curve.size} samples")
      curve
    rescue Error => e
      UI.warn("Visual delta scan failed (#{e.message.lines.first&.strip}); planning without it")
      nil
    end

    # Pass 2 - one cheap text-only agent call over the transcript.
    def transcript_nominations(meta, transcript)
      return [] if transcript.nil? || transcript.empty?

      UI.info('Planning frames from transcript cues (text-only agent call)')
      Frames::Planner.new(agent: agent, max_frames: frame_budget(meta['duration_s']))
                     .plan(transcript, meta['duration_s'])
    end

    def dedupe_frames(frames)
      return frames if @options[:keep_duplicates]

      deduped = Frames::Fingerprint.dedupe(frames)
      dropped = frames.size - deduped.size
      if dropped.positive?
        UI.info("Dropped #{dropped} near-duplicate frame(s); #{deduped.size} remain")
        @extractor.write_index(deduped, workspace.frames_dir)
      end
      deduped
    end

    def plan_breakdown(candidates)
      both = candidates.count { |c| c.sources.include?(:transcript) && c.sources.include?(:delta) }
      cue = candidates.count { |c| c.sources == [:transcript] }
      visual = candidates.count { |c| c.sources == [:delta] }
      coverage = candidates.count { |c| c.sources.include?(:coverage) }
      "#{both} both, #{cue} cue-only, #{visual} visual-only, #{coverage} coverage"
    end

    def persist_frame_plan(candidates)
      workspace.write('frame_plan.json', JSON.pretty_generate(
                                           candidates.map do |c|
                                             { 'seconds' => c.seconds, 'sources' => c.sources.map(&:to_s),
                                               'reason' => c.reason, 'delta_score' => c.delta_score,
                                               'provenance' => c.provenance }
                                           end
                                         ))
    end

    # -- stage 4: chunk plan ---------------------------------------------------

    def persist_chunk_plan(chunks, transcript_source)
      plan = chunks.map do |chunk|
        { 'index' => chunk.index,
          'window' => "#{Clock.hhmmss(chunk.start_s)}-#{Clock.hhmmss(chunk.end_s)}",
          'start_s' => chunk.start_s, 'end_s' => chunk.end_s,
          'frames' => chunk.frames.size, 'segments' => chunk.transcript.size }
      end
      workspace.write('chunks.json', JSON.pretty_generate(
                                       { 'transcript_source' => transcript_source, 'chunk_window' => chunk_window,
                                         'chunk_frames' => chunk_frames, 'chunks' => plan }
                                     ))
    end

    # Debug/tuning mode: everything up to (but excluding) the agent calls.
    # Writes the exact prompt for every chunk so they can be reviewed before
    # any tokens are spent. Prior-chunk summaries only exist at run time, so
    # prompts carry a placeholder note in that slot. Chunks that already have
    # a real summary keep their real prompt - placeholders never clobber the
    # record of what was actually sent.
    def prepare_only(chunks)
      chunks.each do |chunk|
        next if File.exist?(summary_path(chunk.index))

        prompt = Prompts.describe_chunk(
          chunk, prior_summary: '(filled at run time from the previous chunk)'
        )
        File.write(prompt_path(chunk.index), prompt)
      end
      # Fusion needs one text-only planning call to produce the very plan
      # this mode exists to review, so claiming "no agent calls" would be
      # a lie. Only the expensive vision calls are skipped.
      UI.step("Prepared #{chunks.size} chunk(s); no vision calls made")
      UI.info("Review prompts/ frames/ transcript.json chunks.json under #{workspace.dir} " \
              '(or run: mdai inspect <input>)')
      workspace.dir
    end

    def prompt_path(index)
      File.join(workspace.prompts_dir, format('chunk_%02d.txt', index))
    end

    def summary_path(index)
      File.join(workspace.summaries_dir, format('chunk_%02d.md', index))
    end

    # -- stage 5: describe (map) ---------------------------------------------

    def describe_stage(chunks, transcript_source)
      config = agent_stage_config(transcript_source)
      workspace.sweep_summaries! if force? || !workspace.stage_fresh?('describe', config)

      # Recorded BEFORE the work, not after: the sweep has already run, so
      # if a chunk fails the next run must see a matching config and skip
      # the sweep - otherwise it deletes the summaries that did complete
      # and the resume cache is dead exactly when it is needed.
      workspace.record_stage('describe', config)
      concurrency > 1 ? describe_parallel(chunks) : describe_sequential(chunks)
    end

    def concurrency
      [@options[:concurrency] || 1, 1].max
    end

    # Sequential keeps the carry-forward chain: each chunk sees a running
    # summary of what came before, which preserves narrative continuity.
    def describe_sequential(chunks)
      priors = []
      chunks.map do |chunk|
        summary = describe_chunk(chunk, chunks.size, priors)
        carry = carry_forward(summary)
        priors << carry if carry
        summary
      end
    end

    # Parallel trades that continuity for wall-clock: chunks are
    # independent, so they cannot see each other's summaries. Each still
    # carries its own transcript slice, and the synthesis pass sees them
    # all, so the loss is bounded to cross-chunk callbacks.
    def describe_parallel(chunks)
      announce_parallel(chunks.size)
      results = Array.new(chunks.size)
      errors = Queue.new
      queue = Queue.new
      chunks.each_with_index { |chunk, index| queue << [chunk, index] }

      Array.new([concurrency, chunks.size].min) do
        Thread.new do
          # join surfaces failures below; without this each worker also
          # dumps a raw backtrace to stderr.
          Thread.current.report_on_exception = false
          loop do
            chunk, index = begin
              queue.pop(true)
            rescue ThreadError
              break
            end
            begin
              results[index] = describe_chunk(chunk, chunks.size, [])
            rescue Error => e
              # Let siblings finish so their summaries reach the cache -
              # a re-run then resumes instead of redoing everything.
              errors << e
            end
          end
        end
      end.each(&:join)

      raise errors.pop unless errors.empty?

      results
    end

    def describe_chunk(chunk, total, priors)
      path = summary_path(chunk.index)
      return File.read(path) if File.exist?(path)

      UI.step("Describing chunk #{chunk.index + 1}/#{total} " \
              "(#{Clock.hhmmss(chunk.start_s)}-#{Clock.hhmmss(chunk.end_s)}, #{chunk.frames.size} frames)")
      prompt = Prompts.describe_chunk(chunk, prior_summary: priors.last(10).join("\n"))
      File.write(prompt_path(chunk.index), prompt)
      summary = agent.complete(prompt: prompt, images: chunk.frames.map(&:path))
      File.write(path, summary)
      summary
    end

    def announce_parallel(total)
      UI.info("Describing #{total} chunks, #{concurrency} at a time (no carry-forward)")
      return unless (@options[:agent] || 'claude-cli') == 'claude-cli'

      UI.warn('Running the claude CLI concurrently is not well proven; if calls fail or hang, ' \
              'use --concurrency 1, or --agent anthropic which sends a whole chunk in one request')
    end

    def carry_forward(summary)
      summary[/\*\*Carry-forward:\*\*\s*(.+)/, 1]
    end

    # -- single pass ------------------------------------------------------------

    def single_pass?(frames)
      mode = @options[:single_pass]
      return true if mode == :always
      return false if mode == :never

      frames.size <= (@options[:single_pass_max_frames] || SINGLE_PASS_MAX_FRAMES)
    end

    def single_pass_stage(frames, transcript, metadata)
      config = agent_stage_config(metadata.transcript_source).merge(mode: 'single_pass')
      if !force? && workspace.stage_fresh?('single_pass', config) && workspace.exist?('synthesis.md')
        return workspace.read('synthesis.md')
      end

      UI.step("Describing the whole movie in one pass (#{frames.size} frames)")
      prompt = Prompts.describe_whole(frames, transcript, metadata)
      File.write(File.join(workspace.prompts_dir, 'single_pass.txt'), prompt)
      body = agent.complete(prompt: prompt, images: frames.map(&:path))
      workspace.write('synthesis.md', body)
      workspace.record_stage('single_pass', config)
      body
    end

    # -- stage 6: synthesize (reduce) -----------------------------------------

    def synthesize_stage(summaries, metadata)
      config = agent_stage_config(metadata.transcript_source)
      if !force? && workspace.stage_fresh?('synthesize', config) && workspace.exist?('synthesis.md')
        return workspace.read('synthesis.md')
      end

      UI.step('Synthesizing document')
      prompt = Prompts.synthesize(summaries, metadata)
      File.write(File.join(workspace.prompts_dir, 'synthesis.txt'), prompt)
      synthesis = agent.complete(prompt: prompt, images: [])
      workspace.write('synthesis.md', synthesis)
      workspace.record_stage('synthesize', config)
      synthesis
    end

    # -- stage 7: render ------------------------------------------------------

    def render_stage(metadata, synthesis, transcript)
      output = @options[:output] || "#{source.slug}.md"
      # Atomic: never leave a half-written document on crash.
      tmp = "#{output}.mdai-tmp"
      File.write(tmp, Renderer.render(metadata, synthesis, transcript))
      File.rename(tmp, output)
      UI.step("Wrote #{output}")
      output
    end

    # -- stage configs ----------------------------------------------------------

    def transcript_config
      {
        strategy: @options[:transcript] || 'auto',
        whisper_model: @options[:whisper_model] || TranscriptSources::Whisper::DEFAULT_MODEL
      }
    end

    def frames_config(strategy, duration_s)
      config = {
        strategy: strategy,
        scene_threshold: @options[:scene_threshold],
        interval: @options[:interval],
        max_frames: frame_budget(duration_s)
      }
      # Every strategy but 'scene' consults the transcript, so the plan
      # depends on both the transcript content and the planning model -
      # a change to either must re-plan and re-extract.
      if strategy != 'scene' && workspace.exist?('transcript.json')
        config[:planner] = { agent: @options[:agent] || 'claude-cli', model: agent_model }
        config[:transcript_digest] = Digest::MD5.hexdigest(workspace.read('transcript.json'))
      end
      config
    end

    # Agent stages depend on who generates (agent/model), what was heard
    # (transcript_source), how the timeline was windowed, and the exact
    # upstream content (digest of the transcript + frame index artifacts) -
    # so any upstream change, including a frames-only run later upgraded to
    # a full run, invalidates them.
    def agent_stage_config(transcript_source)
      {
        agent: @options[:agent] || 'claude-cli',
        model: agent_model,
        transcript_source: transcript_source,
        chunk_window: chunk_window,
        chunk_frames: chunk_frames,
        inputs: upstream_digest(transcript_source)
      }
    end

    def chunk_window
      @options[:chunk_window] || Chunker::DEFAULT_WINDOW_SECONDS
    end

    def chunk_frames
      @options[:chunk_frames] || Chunker::DEFAULT_FRAMES_PER_WINDOW
    end

    def upstream_digest(transcript_source)
      transcript_part = if transcript_source != 'none' && workspace.exist?('transcript.json')
                          workspace.read('transcript.json')
                        else
                          'none'
                        end
      index_path = File.join(workspace.frames_dir, 'index.json')
      frames_part = File.exist?(index_path) ? File.read(index_path) : 'none'
      Digest::MD5.hexdigest("#{transcript_part} #{frames_part}")
    end

    # -- helpers ---------------------------------------------------------------

    def build_metadata(meta, transcript_source, frame_count)
      Metadata.new(
        title: meta['title'],
        source: source.input,
        duration_s: meta['duration_s'],
        generated_at: Time.now.utc.iso8601,
        agent: @options[:agent] || 'claude-cli',
        model: agent_model,
        frame_count: frame_count,
        transcript_source: transcript_source
      )
    end

    def agent_model
      (agent.respond_to?(:model) && agent.model) || 'cli-default'
    end

    def agent_options
      opts = { model: @options[:model], workspace_dir: @workspace.dir }
      opts[:timeout] = @options[:agent_timeout] if @options[:agent_timeout]
      opts[:max_tokens] = @options[:max_output_tokens] if @options[:max_output_tokens]
      opts[:isolated_session] = true if concurrency > 1
      opts
    end

    # Explicit --max-frames always wins; otherwise the budget is sensed
    # from the video's own duration.
    def frame_budget(duration_s)
      return @options[:max_frames] if @options[:max_frames]
      return BASE_FRAMES unless duration_s.to_f.positive?

      scaled = BASE_FRAMES * Math.sqrt(duration_s.to_f / BASE_DURATION_S)
      scaled.round.clamp(MIN_FRAMES, MAX_FRAMES)
    end

    def build_extractor(duration_s)
      extractor_options = {
        scene_threshold: @options[:scene_threshold],
        interval: @options[:interval],
        max_frames: frame_budget(duration_s)
      }.compact
      Frames::Extractor.new(**extractor_options)
    end

    def run_command(argv)
      UI.debug(argv.join(' '))
      _stdout, stderr, status = Open3.capture3(*argv)
      raise CommandError.new(argv.join(' '), stderr) unless status.success?
    end
  end
end
