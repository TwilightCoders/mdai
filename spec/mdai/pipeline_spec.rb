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
  let(:extractor) { instance_double(Mdai::Frames::Extractor, extract: frames, extract_at: frames) }

  let(:options) { { workdir: workdir, output: output } }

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

    describe 'transcript-guided frame strategy' do
      let(:plan_json) { '{"timestamps": [{"seconds": 10, "reason": "deixis"}, {"seconds": 700, "reason": "chart"}]}' }

      it 'plans timestamps from the transcript then extracts exactly those' do
        planning_agent = Mdai::Agents::Fake.new(responses: [plan_json])
        build_pipeline(options.merge(frame_strategy: 'transcript'), planning_agent).run

        expect(extractor).to have_received(:extract_at)
          .with(input, File.join(workdir, 'frames'), [10.0, 700.0])
        expect(extractor).not_to have_received(:extract)
        plan = JSON.parse(File.read(File.join(workdir, 'frame_plan.json')))
        expect(plan.first).to include('seconds' => 10.0, 'reason' => 'deixis')
        # plan call + 2 describes + synthesis
        expect(planning_agent.calls.size).to eq(4)
        expect(planning_agent.calls.first[:images]).to eq([])
      end

      it 'falls back to auto when planning yields nothing' do
        unhelpful = Mdai::Agents::Fake.new(responses: ['no json here'])
        build_pipeline(options.merge(frame_strategy: 'transcript'), unhelpful).run

        expect(extractor).to have_received(:extract)
      end

      it 'falls back to auto without a transcript' do
        build_pipeline(options.merge(frame_strategy: 'transcript', frames_only: true)).run

        expect(extractor).to have_received(:extract)
        expect(extractor).not_to have_received(:extract_at)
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

        expect(first_config['max_frames']).to be_nil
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

      it 're-resolves the transcript when the strategy changes, without --force' do
        build_pipeline.run
        build_pipeline(options.merge(transcript: 'embedded')).run

        expect(Mdai::TranscriptSources::Resolver).to have_received(:resolve).twice
      end
    end
  end
end
