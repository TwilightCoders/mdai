require 'spec_helper'

RSpec.describe Mdai::Source do
  describe 'classification' do
    it 'recognizes URLs' do
      expect(described_class.new('https://example.com/v/abc')).to be_url
      expect(described_class.new('HTTP://EXAMPLE.COM')).to be_url
    end

    it 'treats everything else as a file' do
      expect(described_class.new('/tmp/movie.mp4')).to be_file
    end
  end

  describe '#id' do
    it 'is a stable 8-char digest' do
      a = described_class.new('/tmp/movie.mp4')
      b = described_class.new('/tmp/movie.mp4')
      expect(a.id).to eq(b.id)
      expect(a.id).to match(/\A[0-9a-f]{8}\z/)
    end
  end

  describe '#slug' do
    it 'builds a filesystem-safe name from a file path' do
      expect(described_class.new('/tmp/My Movie (2026).mp4').slug).to eq('My_Movie_2026')
    end

    it 'builds a slug from URL host and path' do
      slug = described_class.new('https://example.com/watch/abc-123').slug
      expect(slug).to eq('example_com_abc_123')
    end

    it 'caps slug length' do
      long = described_class.new("/tmp/#{'a' * 100}.mp4")
      expect(long.slug.length).to be <= 48
    end

    it 'keeps unicode characters in file slugs' do
      expect(described_class.new('/tmp/映画タイトル.mp4').slug).to eq('映画タイトル')
    end

    it 'preserves non-ASCII URLs instead of collapsing them' do
      slug = described_class.new('https://例え.テスト/動画.mp4').slug
      expect(slug).to include('例え')
      expect(slug).to include('動画')
    end
  end

  describe '#remote_title' do
    let(:url) { described_class.new('https://example.com/watch/abc') }

    it 'asks yt-dlp for the real title of a URL source' do
      allow(Mdai::Dependencies).to receive(:available?).with('yt-dlp').and_return(true)
      ok = instance_double(Process::Status, success?: true)
      allow(Open3).to receive(:capture3)
        .with('yt-dlp', '--print', 'title', '--skip-download', 'https://example.com/watch/abc')
        .and_return(["Real Video Title\n", '', ok])

      expect(url.remote_title).to eq('Real Video Title')
    end

    it 'is nil when yt-dlp is unavailable' do
      allow(Mdai::Dependencies).to receive(:available?).and_return(false)
      expect(url.remote_title).to be_nil
    end

    it 'is nil for local files' do
      expect(described_class.new('/tmp/movie.mp4').remote_title).to be_nil
    end

    it 'is nil when the lookup fails' do
      allow(Mdai::Dependencies).to receive(:available?).and_return(true)
      failed = instance_double(Process::Status, success?: false)
      allow(Open3).to receive(:capture3).and_return(['', 'boom', failed])
      expect(url.remote_title).to be_nil
    end
  end

  describe '#title' do
    it 'uses the basename for files' do
      expect(described_class.new('/tmp/My Movie.mp4').title).to eq('My Movie')
    end

    it 'humanizes the slug for URLs' do
      expect(described_class.new('https://example.com/watch/abc').title).to eq('example com abc')
    end
  end
end
