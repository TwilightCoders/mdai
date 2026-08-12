require 'spec_helper'

RSpec.describe Mdai::Clock do
  describe '.hhmmss' do
    it 'formats zero' do
      expect(described_class.hhmmss(0)).to eq('00:00:00')
    end

    it 'formats hours, minutes and seconds' do
      expect(described_class.hhmmss(3725)).to eq('01:02:05')
    end

    it 'rounds fractional seconds' do
      expect(described_class.hhmmss(125.5)).to eq('00:02:06')
    end

    it 'clamps negative values to zero' do
      expect(described_class.hhmmss(-5)).to eq('00:00:00')
    end
  end

  describe '.parse_clock' do
    it 'parses HH:MM:SS.mmm' do
      expect(described_class.parse_clock('01:02:05.500')).to eq(3725.5)
    end

    it 'parses MM:SS.mmm' do
      expect(described_class.parse_clock('02:05.500')).to eq(125.5)
    end

    it 'parses SRT comma milliseconds' do
      expect(described_class.parse_clock('00:00:01,250')).to eq(1.25)
    end

    it 'parses bare seconds' do
      expect(described_class.parse_clock('125.5')).to eq(125.5)
    end

    it 'raises on unparseable input' do
      expect { described_class.parse_clock('') }.to raise_error(ArgumentError)
    end
  end
end
