require 'spec_helper'

RSpec.describe Mdai::Dependencies do
  describe '.check!' do
    it 'passes when everything is available' do
      allow(described_class).to receive(:available?).and_return(true)
      expect { described_class.check!('ffmpeg', 'yt-dlp') }.not_to raise_error
    end

    it 'raises with install suggestions for missing commands' do
      allow(described_class).to receive(:available?) { |cmd| cmd == 'ffmpeg' }
      expect { described_class.check!('ffmpeg', 'yt-dlp') }
        .to raise_error(Mdai::DependencyError, /yt-dlp \(brew install yt-dlp\)/)
    end

    it 'accepts an array' do
      allow(described_class).to receive(:available?).and_return(false)
      expect { described_class.check!(%w[ffmpeg]) }.to raise_error(Mdai::DependencyError)
    end
  end
end
