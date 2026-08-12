require 'spec_helper'

RSpec.describe Mdai::TranscriptSources::YtDlp do
  subject(:ytdlp) { described_class.new }

  let(:source) { Mdai::Source.new('https://example.com/watch/abc') }
  let(:root) { Dir.mktmpdir }
  let(:workspace) { Mdai::Workspace.new(source, workdir: File.join(root, 'ws')) }

  after { FileUtils.remove_entry(root) }

  describe '#available?' do
    it 'requires a URL and yt-dlp' do
      allow(Mdai::Dependencies).to receive(:available?).with('yt-dlp').and_return(true)
      expect(ytdlp.available?(source)).to be(true)
      expect(ytdlp.available?(Mdai::Source.new('/tmp/movie.mp4'))).to be(false)
    end
  end

  describe '#fetch' do
    it 'parses the downloaded captions' do
      allow(ytdlp).to receive(:download_subs) do |_url, ws|
        File.write(ws.path('ytsub.en.vtt'), fixture('sample.vtt'))
      end

      transcript = ytdlp.fetch(source, workspace)
      expect(transcript.size).to eq(3)
    end

    it 'returns nil when no captions were produced' do
      allow(ytdlp).to receive(:download_subs)
      expect(ytdlp.fetch(source, workspace)).to be_nil
    end
  end
end
