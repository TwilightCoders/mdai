require 'spec_helper'

RSpec.describe Mdai::CLI do
  def parse(*argv)
    described_class.new([]).parse(argv)
  end

  describe '#parse' do
    it 'dispatches subcommands' do
      expect(parse('version').first).to eq(:version)
      expect(parse('deps').first).to eq(:deps)
      expect(parse('help').first).to eq(:help)
      expect(parse.first).to eq(:help)
      expect(parse('--help').first).to eq(:help)
    end

    it 'treats the first positional as the input' do
      command, input, = parse('movie.mp4')
      expect(command).to eq(:run)
      expect(input).to eq('movie.mp4')
    end

    it 'collects flags into options' do
      _, input, options = parse('movie.mp4', '-o', 'out.md', '--agent', 'anthropic',
                                '--model', 'claude-opus-4-8', '--transcript', 'embedded',
                                '--scene-threshold', '0.3', '--interval', '30',
                                '--max-frames', '60', '--workdir', '/tmp/ws',
                                '--force', '--verbose')
      expect(input).to eq('movie.mp4')
      expect(options).to include(
        output: 'out.md', agent: 'anthropic', model: 'claude-opus-4-8',
        transcript: 'embedded', scene_threshold: 0.3, interval: 30,
        max_frames: 60, workdir: '/tmp/ws', force: true, verbose: true
      )
    end

    it 'supports frames-only mode' do
      _, _, options = parse('movie.mp4', '--frames-only')
      expect(options[:frames_only]).to be(true)
    end

    it 'parses the debug/tuning flags' do
      _, _, options = parse('movie.mp4', '--prepare-only', '--chunk-frames', '8', '--chunk-window', '300')
      expect(options).to include(prepare_only: true, chunk_frames: 8, chunk_window: 300)
    end

    it 'parses and validates the frame strategy' do
      _, _, options = parse('movie.mp4', '--frame-strategy', 'transcript')
      expect(options[:frame_strategy]).to eq('transcript')
      expect { parse('movie.mp4', '--frame-strategy', 'psychic') }.to raise_error(ArgumentError, /psychic/)
    end

    it 'dispatches inspect with its input' do
      command, input, = parse('inspect', 'movie.mp4')
      expect(command).to eq(:inspect)
      expect(input).to eq('movie.mp4')
    end

    it 'requires an input for inspect' do
      expect { parse('inspect') }.to raise_error(ArgumentError, /inspect needs an input/)
    end

    it 'rejects non-positive chunk flags' do
      expect { parse('movie.mp4', '--chunk-frames', '0') }.to raise_error(ArgumentError, /positive/)
      expect { parse('movie.mp4', '--chunk-window', '-5') }.to raise_error(ArgumentError, /positive/)
    end

    it 'rejects non-positive agent timeouts' do
      expect { parse('movie.mp4', '--agent-timeout', '0') }.to raise_error(ArgumentError, /agent-timeout.*positive/)
    end

    it 'rejects unknown agents' do
      expect { parse('movie.mp4', '--agent', 'skynet') }.to raise_error(ArgumentError, /skynet/)
    end

    it 'rejects unknown transcript modes' do
      expect { parse('movie.mp4', '--transcript', 'psychic') }.to raise_error(ArgumentError, /psychic/)
    end

    it 'rejects conflicting verbosity flags' do
      expect { parse('movie.mp4', '--verbose', '--quiet') }.to raise_error(ArgumentError, /mutually exclusive/)
    end

    it 'rejects non-positive interval and max-frames' do
      expect { parse('movie.mp4', '--interval', '0') }.to raise_error(ArgumentError, /positive/)
      expect { parse('movie.mp4', '--max-frames', '0') }.to raise_error(ArgumentError, /positive/)
    end

    it 'rejects unknown flags' do
      expect { parse('movie.mp4', '--what') }.to raise_error(OptionParser::InvalidOption)
    end
  end

  describe '#print_inspect' do
    let(:root) { Dir.mktmpdir }
    let(:input) { File.join(root, 'movie.mp4').tap { |path| FileUtils.touch(path) } }

    after { FileUtils.remove_entry(root) }

    def inspect_output(workdir)
      cli = described_class.new([])
      output = StringIO.new
      original = $stdout
      $stdout = output
      cli.send(:print_inspect, input, { workdir: workdir })
      output.string
    ensure
      $stdout = original
    end

    it 'reports a missing workspace without creating it' do
      workdir = File.join(root, 'nope')
      expect(inspect_output(workdir)).to include('No mdai workspace exists yet')
      expect(File.directory?(workdir)).to be(false)
    end

    it 'tolerates corrupt artifacts from a killed run' do
      workdir = File.join(root, 'ws')
      workspace = Mdai::Workspace.new(Mdai::Source.new(input), workdir: workdir)
      workspace.write('meta.json', '{"title": "trunc')
      workspace.write('transcript.json', 'not json either')

      output = inspect_output(workdir)
      expect(output).to include('corrupt (meta.json')
      expect(output).to include('corrupt (transcript.json')
    end

    it 'flags summaries from an older chunking as stale' do
      workdir = File.join(root, 'ws')
      workspace = Mdai::Workspace.new(Mdai::Source.new(input), workdir: workdir)
      workspace.write('chunks.json', JSON.generate(
                                       { 'transcript_source' => 'embedded', 'chunk_window' => 60,
                                         'chunk_frames' => 5,
                                         'chunks' => [{ 'index' => 0, 'window' => '00:00:00-00:01:00',
                                                        'frames' => 5, 'segments' => 3 }] }
                                     ))
      workspace.record_stage('describe', { chunk_window: 600, chunk_frames: 20 })
      File.write(File.join(workspace.summaries_dir, 'chunk_00.md'), 'old summary')

      expect(inspect_output(workdir)).to include('[stale - from an older chunking]')
    end
  end

  describe '#help_text' do
    it 'mentions usage and key flags' do
      help = described_class.new([]).help_text
      expect(help).to include('Usage: mdai <url|file>')
      expect(help).to include('--agent')
      expect(help).to include('--max-frames')
    end
  end
end
