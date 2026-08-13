require 'spec_helper'

RSpec.describe Mdai::Pipeline do
  let(:root) { Dir.mktmpdir }
  let(:input) { File.join(root, 'movie.mp4').tap { |path| FileUtils.touch(path) } }
  let(:workdir) { File.join(root, 'ws') }
  let(:output) { File.join(root, 'out.md') }

  let(:transcript) do
    Mdai::Transcript.new([
                           Mdai::Transcript::Segment.new(start_s: 5.0, end_s: 9.0, text: 'Opening line.',
                                                         speaker: 'NARRATOR'),
                           Mdai::Transcript::Segment.new(start_s: 650.0, end_s: 655.0, text: 'Later line.',
                                                         speaker: nil)
                         ])
  end

  let(:frames) do
    [
      Mdai::Frames::Frame.new(path: '/frames/frame_00010.00.jpg', seconds: 10.0),
      Mdai::Frames::Frame.new(path: '/frames/frame_00700.00.jpg', seconds: 700.0)
    ]
  end

  let(:agent) { Mdai::Agents::Fake.new }
  let(:extractor) do
    instance_double(Mdai::Frames::Extractor, extract: frames, extract_at: frames, write_index: nil)
  end

  # Mechanics specs pin the legacy scene path and the chunked path so they
  # exercise caching and rendering rather than planning or mode selection;
  # fusion and single-pass each have their own block below.
  let(:options) do
    { workdir: workdir, output: output, frame_strategy: 'scene', single_pass: :never }
  end

  def build_pipeline(opts = options, pipeline_agent = agent)
    described_class.new(input, opts, agent: pipeline_agent, extractor: extractor)
  end

  before do
    allow(Mdai::Probe).to receive(:duration).and_return(1200.0)
    allow(Mdai::TranscriptSources::Resolver).to receive(:resolve).and_return([transcript, 'embedded'])
  end

  after { FileUtils.remove_entry(root) }

  it 'raises for missing inputs' do
    expect { described_class.new(File.join(root, 'nope.mp4')) }.to raise_error(Mdai::Error, /not found/)
  end

  describe '#run' do
    it 'produces the final document end to end' do
      path = build_pipeline.run
      expect(path).to eq(output)

      doc = File.read(path)
      expect(doc).to include('title: movie')
      expect(doc).to include('transcript_source: embedded')
      expect(doc).to include('# movie')
      expect(doc).to include('FAKE RESPONSE 3') # the synthesis (after 2 chunk calls)
      expect(doc).to include('[00:00:05] NARRATOR: Opening line.')
    end

    it 'calls the agent once per chunk plus once for synthesis' do
      build_pipeline.run
      expect(agent.calls.size).to eq(3)
      expect(agent.calls[0][:images]).to eq(['/frames/frame_00010.00.jpg'])
      expect(agent.calls[1][:images]).to eq(['/frames/frame_00700.00.jpg'])
      expect(agent.calls[2][:images]).to eq([])
    end

    it 'threads the carry-forward into the next chunk prompt' do
      build_pipeline.run
      expect(agent.calls[1][:prompt]).to include('fake continuity 1')
    end

    it 'skips all cached stages on re-run' do
      build_pipeline.run
      second_agent = Mdai::Agents::Fake.new
      build_pipeline(options, second_agent).run

      expect(second_agent.calls).to be_empty
      expect(Mdai::TranscriptSources::Resolver).to have_received(:resolve).once
    end

    it 'redoes stages with force' do
      build_pipeline.run
      second_agent = Mdai::Agents::Fake.new
      build_pipeline(options.merge(force: true), second_agent).run

      expect(second_agent.calls.size).to eq(3)
      expect(Mdai::TranscriptSources::Resolver).to have_received(:resolve).twice
    end

    it 'degrades to a frames-only document' do
      path = build_pipeline(options.merge(frames_only: true)).run

      doc = File.read(path)
      expect(Mdai::TranscriptSources::Resolver).not_to have_received(:resolve)
      expect(doc).to include('transcript_source: none')
      expect(doc).to include('## Warning')
      expect(doc).not_to include('## Full Transcript')
    end

    it 'records agent and model provenance' do
      doc = File.read(build_pipeline.run)
      expect(doc).to include('agent: claude-cli')
      expect(doc).to include('model: fake-model')
    end

    it 'persists the exact prompts and the chunk plan as debug artifacts' do
      build_pipeline.run

      prompts = Dir.glob(File.join(workdir, 'prompts', '*.txt')).map { |p| File.basename(p) }
      expect(prompts).to eq(['chunk_00.txt', 'chunk_01.txt', 'synthesis.txt'])
      expect(File.read(File.join(workdir, 'prompts', 'chunk_00.txt'))).to include('00:00:00-00:10:00')

      plan = JSON.parse(File.read(File.join(workdir, 'chunks.json')))
      expect(plan['chunks'].size).to eq(2)
      expect(plan['chunks'].first).to include('frames' => 1)
    end

    describe 'frame planning strategies' do
      let(:plan_json) { '{"timestamps": [{"seconds": 10, "reason": "deixis"}, {"seconds": 700, "reason": "chart"}]}' }
      let(:delta) do
        samples = (0..120).map { |i| [i * 10.0, 0.05] }
        samples[3] = [30.0, 2.0]
        Mdai::Frames::DeltaCurve.new(
          samples.map { |t, s| Mdai::Frames::DeltaCurve::Sample.new(t: t, score: s) }
        )
      end

      before do
        allow(Mdai::Frames::DeltaCurve).to receive(:scan).and_return(delta)
        # dedupe shells out to ffmpeg for the perceptual hash; these specs
        # must stay offline and tool-free (CI runners have no ffmpeg).
        allow(Mdai::Frames::Fingerprint).to receive(:dedupe) { |kept| kept }
      end

      it 'fuses visual deltas with transcript cues by default' do
        planning_agent = Mdai::Agents::Fake.new(responses: [plan_json])
        build_pipeline({ workdir: workdir, output: output }, planning_agent).run

        expect(Mdai::Frames::DeltaCurve).to have_received(:scan)
        expect(extractor).to have_received(:extract_at)
        expect(extractor).not_to have_received(:extract)

        plan = JSON.parse(File.read(File.join(workdir, 'frame_plan.json')))
        expect(plan.flat_map { |c| c['sources'] }.uniq).to include('transcript', 'delta')
        expect(plan.map { |c| c['reason'] }).to include('deixis')
      end

      it 'caches the delta curve as a reviewable artifact' do
        build_pipeline({ workdir: workdir, output: output }, Mdai::Agents::Fake.new(responses: [plan_json])).run
        cached = File.join(workdir, 'frames', 'delta_curve.json')
        expect(File).to exist(cached)
        expect(JSON.parse(File.read(cached)).first).to include('t', 'score')
      end

      it 'plans from deltas alone when there is no transcript' do
        build_pipeline({ workdir: workdir, output: output, frames_only: true }).run

        expect(extractor).to have_received(:extract_at)
        plan = JSON.parse(File.read(File.join(workdir, 'frame_plan.json')))
        expect(plan.flat_map { |c| c['sources'] }.uniq).not_to include('transcript')
      end

      it 'skips the delta scan for the transcript-only strategy' do
        planning_agent = Mdai::Agents::Fake.new(responses: [plan_json])
        build_pipeline(options.merge(frame_strategy: 'transcript'), planning_agent).run

        expect(Mdai::Frames::DeltaCurve).not_to have_received(:scan)
        expect(extractor).to have_received(:extract_at)
      end

      it 'falls back to scene detection when planning yields nothing' do
        unhelpful = Mdai::Agents::Fake.new(responses: ['no json here'])
        allow(Mdai::Frames::DeltaCurve).to receive(:scan).and_return(Mdai::Frames::DeltaCurve.new)
        build_pipeline(options.merge(frame_strategy: 'transcript'), unhelpful).run

        expect(extractor).to have_received(:extract)
      end

      it 'drops near-duplicate frames before describing' do
        allow(Mdai::Frames::Fingerprint).to receive(:dedupe).and_return([frames.first])
        build_pipeline({ workdir: workdir, output: output },
                       Mdai::Agents::Fake.new(responses: [plan_json])).run

        expect(Mdai::Frames::Fingerprint).to have_received(:dedupe)
      end
    end

    describe 'frame budget sensing' do
      def budget_for(seconds)
        build_pipeline.send(:frame_budget, seconds)
      end

      it 'scales sub-linearly with duration' do
        expect(budget_for(60)).to eq(13)      # 1 min
        expect(budget_for(300)).to eq(30)     # 5 min
        expect(budget_for(900)).to eq(52)     # 15 min
        expect(budget_for(3600)).to eq(104)   # 1 hour
      end

      it 'clamps to a sane floor and ceiling' do
        expect(budget_for(1)).to eq(described_class::MIN_FRAMES)
        expect(budget_for(100_000)).to eq(described_class::MAX_FRAMES)
      end

      it 'never spends more than 24x the frames for 24x the runtime' do
        expect(budget_for(7200)).to be < budget_for(300) * 24
      end

      it 'defers to an explicit --max-frames' do
        pipeline = described_class.new(input, options.merge(max_frames: 7),
                                       agent: agent, extractor: extractor)
        expect(pipeline.send(:frame_budget, 3600)).to eq(7)
      end

      it 'falls back to the base budget when duration is unknown' do
        expect(budget_for(nil)).to eq(described_class::BASE_FRAMES)
        expect(budget_for(0)).to eq(described_class::BASE_FRAMES)
      end
    end

    describe 'single pass' do
      let(:base) { { workdir: workdir, output: output, frame_strategy: 'scene' } }

      it 'describes a short movie in one call instead of map/reduce' do
        one_shot = Mdai::Agents::Fake.new
        path = build_pipeline(base, one_shot).run

        expect(one_shot.calls.size).to eq(1)
        expect(one_shot.calls.first[:images]).to eq(frames.map(&:path))
        expect(one_shot.calls.first[:prompt]).to include('frames spanning the whole movie')
        expect(File.read(path)).to include('# movie')
      end

      it 'writes no per-chunk summaries and caches the body as synthesis.md' do
        build_pipeline(base).run

        expect(Dir.glob(File.join(workdir, 'summaries', 'chunk_*.md'))).to be_empty
        expect(File).to exist(File.join(workdir, 'synthesis.md'))
        expect(File).to exist(File.join(workdir, 'prompts', 'single_pass.txt'))
      end

      it 'reuses the cached body on a re-run' do
        build_pipeline(base).run
        second = Mdai::Agents::Fake.new
        build_pipeline(base, second).run

        expect(second.calls).to be_empty
      end

      it 'chunks when the frame count exceeds the fit threshold' do
        many = Mdai::Agents::Fake.new
        build_pipeline(base.merge(single_pass_max_frames: 1), many).run

        expect(many.calls.size).to eq(3) # 2 chunks + synthesis
      end

      it 'honors an explicit --single-pass over the threshold' do
        forced = Mdai::Agents::Fake.new
        build_pipeline(base.merge(single_pass: :always, single_pass_max_frames: 1), forced).run

        expect(forced.calls.size).to eq(1)
      end
    end

    describe 'concurrency' do
      it 'describes chunks in parallel and still renders them in order' do
        parallel_agent = Mdai::Agents::Fake.new
        path = build_pipeline(options.merge(concurrency: 4), parallel_agent).run

        expect(parallel_agent.calls.size).to eq(3)
        summaries = Dir.glob(File.join(workdir, 'summaries', 'chunk_*.md'))
        expect(summaries.size).to eq(2)
        expect(File.read(path)).to include('# movie')
      end

      it 'keeps carry-forward when run sequentially' do
        build_pipeline.run
        expect(agent.calls[1][:prompt]).to include('fake continuity 1')
      end
    end

    describe '--prepare-only' do
      it 'writes prompts and the plan without any agent call' do
        result = build_pipeline(options.merge(prepare_only: true)).run

        expect(result).to eq(workdir)
        expect(agent.calls).to be_empty
        prompts = Dir.glob(File.join(workdir, 'prompts', 'chunk_*.txt'))
        expect(prompts.size).to eq(2)
        expect(File.read(prompts.min)).to include('filled at run time')
        expect(File.exist?(File.join(workdir, 'chunks.json'))).to be(true)
        expect(File.exist?(output)).to be(false)
      end

      it 'leaves the cache usable by a subsequent full run' do
        build_pipeline(options.merge(prepare_only: true)).run
        path = build_pipeline.run

        expect(agent.calls.size).to eq(3)
        expect(File.read(path)).to include('# movie')
      end

      it 'never clobbers the real prompts of already-described chunks' do
        build_pipeline.run
        real_prompt = File.read(File.join(workdir, 'prompts', 'chunk_00.txt'))

        build_pipeline(options.merge(prepare_only: true)).run
        expect(File.read(File.join(workdir, 'prompts', 'chunk_00.txt'))).to eq(real_prompt)
        expect(real_prompt).not_to include('filled at run time')
      end
    end

    describe 'cache coherence' do
      it 're-describes when chunk windowing changes, without --force' do
        build_pipeline.run
        second_agent = Mdai::Agents::Fake.new
        build_pipeline(options.merge(chunk_frames: 1), second_agent).run

        expect(second_agent.calls.size).to be > 0
      end

      it 're-runs agent stages when the agent changes, without --force' do
        build_pipeline.run
        second_agent = Mdai::Agents::Fake.new
        build_pipeline(options.merge(agent: 'anthropic'), second_agent).run

        expect(second_agent.calls.size).to eq(3)
      end

      it 're-extracts frames when --max-frames changes, without --force' do
        build_pipeline.run
        # The extractor stub never writes index.json, so prove invalidation
        # via the recorded stage config instead.
        first_config = JSON.parse(File.read(File.join(workdir, 'config', 'frames.json')))
        build_pipeline(options.merge(max_frames: 42)).run
        second_config = JSON.parse(File.read(File.join(workdir, 'config', 'frames.json')))

        # With no flag the config records the budget sensed from duration
        # (1200s -> 60), so a changed sensed budget also invalidates.
        expect(first_config['max_frames']).to eq(60)
        expect(second_config['max_frames']).to eq(42)
      end

      it 're-describes when a frames-only run is later upgraded to a full run' do
        build_pipeline(options.merge(frames_only: true)).run
        second_agent = Mdai::Agents::Fake.new
        doc = File.read(build_pipeline(options, second_agent).run)

        expect(second_agent.calls.size).to eq(3)
        expect(doc).to include('transcript_source: embedded')
        expect(doc).not_to include('## Warning')
      end

      it 'resumes from completed chunks after a partial failure' do
        flaky = Mdai::Agents::Fake.new
        call = 0
        allow(flaky).to receive(:complete) do |**_kwargs|
          call += 1
          raise Mdai::AgentError, 'transient' if call == 2

          "FAKE #{call}"
        end
        expect { build_pipeline(options, flaky).run }.to raise_error(Mdai::AgentError)
        expect(Dir.glob(File.join(workdir, 'summaries', 'chunk_*.md')).size).to eq(1)

        # The completed chunk must survive: the next run may not sweep it.
        second = Mdai::Agents::Fake.new
        build_pipeline(options, second).run
        expect(second.calls.size).to eq(2) # remaining chunk + synthesis, not 3
      end

      it 're-resolves the transcript when the strategy changes, without --force' do
        build_pipeline.run
        build_pipeline(options.merge(transcript: 'embedded')).run

        expect(Mdai::TranscriptSources::Resolver).to have_received(:resolve).twice
      end
    end
  end
end
