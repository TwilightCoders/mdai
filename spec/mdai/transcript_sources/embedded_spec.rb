require 'spec_helper'

RSpec.describe Mdai::TranscriptSources::Embedded do
  subject(:embedded) { described_class.new }

  let(:source) { Mdai::Source.new('/tmp/movie.mp4') }
  let(:root) { Dir.mktmpdir }
  let(:workspace) { Mdai::Workspace.new(source, workdir: File.join(root, 'ws')) }

  after { FileUtils.remove_entry(root) }

  describe '#available?' do
    it 'requires a local file and ffmpeg tooling' do
      allow(Mdai::Dependencies).to receive(:available?).and_return(true)
      expect(embedded.available?(source)).to be(true)
      expect(embedded.available?(Mdai::Source.new('https://example.com/v'))).to be(false)
    end

    it 'is false without ffprobe' do
      allow(Mdai::Dependencies).to receive(:available?).and_return(false)
      expect(embedded.available?(source)).to be(false)
    end
  end

  describe '#fetch' do
    it 'returns nil when there is no text subtitle stream' do
      allow(Mdai::Probe).to receive(:text_subtitle_index).with(source.input).and_return(nil)
      expect(embedded.fetch(source, workspace)).to be_nil
    end

    it 'extracts and parses the subtitle stream' do
      allow(Mdai::Probe).to receive(:text_subtitle_index).and_return(0)
      allow(embedded).to receive(:extract) do |_input, _idx, out_path|
        File.write(out_path, fixture('sample.srt'))
      end

      transcript = embedded.fetch(source, workspace)
      expect(transcript.size).to eq(2)
      expect(embedded).to have_received(:extract).with(source.input, 0, workspace.path('embedded.srt'))
    end

    it 'returns nil when extraction produces an empty file' do
      allow(Mdai::Probe).to receive(:text_subtitle_index).and_return(0)
      allow(embedded).to receive(:extract) do |_input, _idx, out_path|
        File.write(out_path, '')
      end
      expect(embedded.fetch(source, workspace)).to be_nil
    end
  end
end
