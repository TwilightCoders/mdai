require 'spec_helper'

RSpec.describe Mdai::TranscriptSources::Whisper do
  subject(:whisper) { described_class.new(hf_token: nil) }

  let(:source) { Mdai::Source.new('/tmp/movie.mp4') }
  let(:root) { Dir.mktmpdir }
  let(:workspace) { Mdai::Workspace.new(source, workdir: File.join(root, 'ws')) }

  after { FileUtils.remove_entry(root) }

  describe '#available?' do
    it 'mirrors whether the transcriptor gem is loaded' do
      expect(whisper.available?(source)).to eq(!defined?(Transcriptor).nil?)
    end
  end

  describe '#fetch' do
    it 'raises a helpful error when transcriptor is missing' do
      allow(whisper).to receive(:available?).and_return(false)
      expect { whisper.fetch(source, workspace) }
        .to raise_error(Mdai::TranscriptUnavailableError, /transcriptor gem/)
    end

    it 'copies the artifact into the workspace and parses it' do
      artifact = File.join(root, 'audio_model-small.vtt')
      File.write(artifact, fixture('sample.vtt'))
      allow(whisper).to receive(:available?).and_return(true)
      allow(whisper).to receive(:transcribe).and_return(artifact)

      transcript = whisper.fetch(source, workspace)
      expect(transcript.size).to eq(3)
      expect(File).to exist(workspace.path('whisper.vtt'))
    end

    it 'parses diarized merged output' do
      artifact = File.join(root, 'merged.txt')
      File.write(artifact, fixture('sample_merged.txt'))
      allow(whisper).to receive(:available?).and_return(true)
      allow(whisper).to receive(:transcribe).and_return(artifact)

      transcript = whisper.fetch(source, workspace)
      expect(transcript.speakers).to contain_exactly('ALEX', 'DALE')
    end
  end
end
