require 'spec_helper'

RSpec.describe Mdai::Transcript::Parsers do
  describe '.parser_for' do
    it 'dispatches on extension' do
      expect(described_class.parser_for('', extension: '.vtt')).to eq(described_class::VTT)
      expect(described_class.parser_for('', extension: '.srt')).to eq(described_class::SRT)
    end

    it 'sniffs WEBVTT content' do
      expect(described_class.parser_for(fixture('sample.vtt'))).to eq(described_class::VTT)
    end

    it 'sniffs transcriptor merged content' do
      expect(described_class.parser_for(fixture('sample_merged.txt'))).to eq(described_class::Merged)
    end

    it 'sniffs SRT content' do
      expect(described_class.parser_for(fixture('sample.srt'))).to eq(described_class::SRT)
    end
  end

  describe '.parse_file' do
    it 'reads and parses by extension' do
      transcript = described_class.parse_file(fixture_path('sample.srt'))
      expect(transcript.size).to eq(2)
    end
  end

  describe '.parse' do
    it 'sniffs and parses raw content' do
      transcript = described_class.parse(fixture('sample_merged.txt'))
      expect(transcript.speakers).to contain_exactly('ALEX', 'DALE')
    end
  end
end
