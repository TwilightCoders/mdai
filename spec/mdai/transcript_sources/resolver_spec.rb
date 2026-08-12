require 'spec_helper'

RSpec.describe Mdai::TranscriptSources::Resolver do
  let(:source) { Mdai::Source.new('/tmp/movie.mp4') }
  let(:root) { Dir.mktmpdir }
  let(:workspace) { Mdai::Workspace.new(source, workdir: File.join(root, 'ws')) }

  let(:transcript) do
    Mdai::Transcript.new([
                           Mdai::Transcript::Segment.new(start_s: 0.0, end_s: 1.0, text: 'hi', speaker: nil)
                         ])
  end

  after { FileUtils.remove_entry(root) }

  def fake_source(key, available:, result: nil, error: nil)
    instance_double(Mdai::TranscriptSources::Base, key: key).tap do |fake|
      allow(fake).to receive(:available?).and_return(available)
      if error
        allow(fake).to receive(:fetch).and_raise(error)
      else
        allow(fake).to receive(:fetch).and_return(result)
      end
    end
  end

  it 'rejects unknown strategies' do
    expect { described_class.resolve(source, workspace, strategy: 'psychic') }
      .to raise_error(ArgumentError, /psychic/)
  end

  describe 'auto strategy' do
    it 'returns the first source that produces a transcript' do
      sources = [
        fake_source('embedded', available: true, result: nil),
        fake_source('ytdlp', available: false),
        fake_source('whisper', available: true, result: transcript)
      ]
      allow(described_class).to receive(:sources).and_return(sources)

      result, key = described_class.resolve(source, workspace)
      expect(result).to eq(transcript)
      expect(key).to eq('whisper')
      expect(sources[1]).not_to have_received(:fetch)
    end

    it 'tolerates source failures and falls through' do
      sources = [
        fake_source('embedded', available: true, error: Mdai::CommandError.new('ffmpeg', 'boom')),
        fake_source('ytdlp', available: true, result: transcript)
      ]
      allow(described_class).to receive(:sources).and_return(sources)

      _result, key = described_class.resolve(source, workspace)
      expect(key).to eq('ytdlp')
    end

    it 'tolerates foreign error types from backends (e.g. transcriptor RuntimeError)' do
      sources = [
        fake_source('whisper', available: true, error: RuntimeError.new('Command failed: ffmpeg ...')),
        fake_source('ytdlp', available: true, result: transcript)
      ]
      allow(described_class).to receive(:sources).and_return(sources)

      _result, key = described_class.resolve(source, workspace)
      expect(key).to eq('ytdlp')
    end

    it 'returns none when nothing produces a transcript' do
      sources = [fake_source('embedded', available: true, result: nil)]
      allow(described_class).to receive(:sources).and_return(sources)

      result, key = described_class.resolve(source, workspace)
      expect(result).to be_nil
      expect(key).to eq('none')
    end
  end

  describe 'explicit strategy' do
    it 'raises when the demanded source is unavailable' do
      sources = [
        fake_source('embedded', available: false),
        fake_source('ytdlp', available: false),
        fake_source('whisper', available: false)
      ]
      allow(described_class).to receive(:sources).and_return(sources)

      expect { described_class.resolve(source, workspace, strategy: 'embedded') }
        .to raise_error(Mdai::TranscriptUnavailableError, /not available/)
    end

    it 'raises when the demanded source produces nothing' do
      sources = [
        fake_source('embedded', available: true, result: nil),
        fake_source('ytdlp', available: false),
        fake_source('whisper', available: false)
      ]
      allow(described_class).to receive(:sources).and_return(sources)

      expect { described_class.resolve(source, workspace, strategy: 'embedded') }
        .to raise_error(Mdai::TranscriptUnavailableError, /produced no transcript/)
    end

    it 'returns the transcript from the demanded source' do
      sources = [
        fake_source('embedded', available: true, result: transcript),
        fake_source('ytdlp', available: false),
        fake_source('whisper', available: false)
      ]
      allow(described_class).to receive(:sources).and_return(sources)

      result, key = described_class.resolve(source, workspace, strategy: 'embedded')
      expect(result).to eq(transcript)
      expect(key).to eq('embedded')
    end
  end
end
