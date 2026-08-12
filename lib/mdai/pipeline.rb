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
    attr_reader :source, :workspace, :agent

    def initialize(input, options = {}, agent: nil, extractor: nil)
      @options = options
      @source = Source.new(input)
      raise Error, "Input not found: #{input}" unless @source.exist?

      @workspace = Workspace.new(@source, workdir: options[:workdir])
      @agent = agent || Agents::Base.build(options[:agent], **agent_options)
      @extractor = extractor || build_extractor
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

      summaries = describe_stage(chunks, transcript_source)
      metadata = build_metadata(meta, transcript_source, frames.size)
      synthesis = synthesize_stage(summaries, metadata)
      render_stage(metadata, synthesis, transcript)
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
      strategy = frame_strategy(transcript)
      config = frames_config(strategy)
      index_path = File.join(workspace.frames_dir, 'index.json')
      if !force? && workspace.stage_fresh?('frames', config) && File.exist?(index_path)
        return JSON.parse(File.read(index_path)).map do |hash|
          Frames::Frame.new(path: hash['path'], seconds: hash['seconds'])
        end
      end

      workspace.sweep_frames!
      UI.step("Extracting frames (#{strategy})")
      frames = extract_frames(strategy, meta, transcript)
      workspace.record_stage('frames', config)
      UI.info("#{frames.size} frames")
      frames
    end

    # 'transcript' needs a transcript to guide it; otherwise fall back.
    def frame_strategy(transcript)
      strategy = @options[:frame_strategy] || 'auto'
      if strategy == 'transcript' && (transcript.nil? || transcript.empty?)
        UI.warn('No transcript available to guide frame selection; using auto strategy')
        return 'auto'
      end
      strategy
    end

    def extract_frames(strategy, meta, transcript)
      if strategy == 'transcript'
        frames = transcript_guided_frames(meta, transcript)
        return frames unless frames.empty?

        UI.warn('Transcript-guided planning produced no frames; using auto strategy')
      end
      @extractor.extract(meta['video_path'], workspace.frames_dir, meta['duration_s'])
    end

    # Two-pass: a cheap text-only agent call nominates timestamps from the
    # transcript, then ffmpeg seeks exactly those moments.
    def transcript_guided_frames(meta, transcript)
      UI.info('Planning frames from the transcript (text-only agent call)')
      planner = Frames::Planner.new(agent: agent, max_frames: @options[:max_frames] ||
                                                             Frames::Extractor::DEFAULT_MAX_FRAMES)
      plan = planner.plan(transcript, meta['duration_s'])
      workspace.write('frame_plan.json', JSON.pretty_generate(plan.map { |e| e.transform_keys(&:to_s) }))
      return [] if plan.empty?

      UI.info("Planned #{plan.size} frames from transcript cues")
      @extractor.extract_at(meta['video_path'], workspace.frames_dir, plan.map { |e| e[:seconds] })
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
      UI.step("Prepared #{chunks.size} chunk(s); no agent calls made")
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

      priors = []
      summaries = chunks.map do |chunk|
        summary = describe_chunk(chunk, chunks.size, priors)
        carry = carry_forward(summary)
        priors << carry if carry
        summary
      end
      workspace.record_stage('describe', config)
      summaries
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

    def carry_forward(summary)
      summary[/\*\*Carry-forward:\*\*\s*(.+)/, 1]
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

    def frames_config(strategy)
      config = {
        strategy: strategy,
        scene_threshold: @options[:scene_threshold],
        interval: @options[:interval],
        max_frames: @options[:max_frames]
      }
      if strategy == 'transcript'
        # The plan derives from the transcript and the planning model, so
        # changes to either re-plan and re-extract.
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
      opts
    end

    def build_extractor
      extractor_options = {
        scene_threshold: @options[:scene_threshold],
        interval: @options[:interval],
        max_frames: @options[:max_frames]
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
