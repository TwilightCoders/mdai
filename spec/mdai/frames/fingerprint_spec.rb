require 'spec_helper'

RSpec.describe Mdai::Frames::Fingerprint do
  describe '.compute' do
    it 'sets a bit wherever a pixel is brighter than its right neighbour' do
      # Row of strictly decreasing values -> every comparison true.
      bytes = ([255, 224, 192, 160, 128, 96, 64, 32, 0] * 8).flatten
      expect(described_class.compute(bytes)).to eq((1 << 64) - 1)
    end

    it 'is zero for a flat image' do
      expect(described_class.compute([128] * 72)).to eq(0)
    end

    it 'differs for visually different images' do
      gradient = ([255, 224, 192, 160, 128, 96, 64, 32, 0] * 8).flatten
      inverse = ([0, 32, 64, 96, 128, 160, 192, 224, 255] * 8).flatten
      expect(described_class.compute(gradient)).not_to eq(described_class.compute(inverse))
    end
  end

  describe '.hamming' do
    it 'counts differing bits' do
      expect(described_class.hamming(0b1010, 0b1000)).to eq(1)
      expect(described_class.hamming(0b1111, 0b1111)).to eq(0)
    end

    it 'is infinite when either hash is missing' do
      expect(described_class.hamming(nil, 1)).to eq(Float::INFINITY)
    end
  end

  describe '.dedupe' do
    def frame(seconds)
      Mdai::Frames::Frame.new(path: "/f/#{seconds}.jpg", seconds: seconds)
    end

    it 'drops near-identical frames and keeps the first of each group' do
      frames = [frame(1), frame(2), frame(3)]
      allow(described_class).to receive(:dhash).and_return(0b0000, 0b0001, 0xFFFF_FFFF)

      kept = described_class.dedupe(frames)
      expect(kept.map(&:seconds)).to eq([1, 3])
    end

    it 'keeps the transcript-nominated frame over a look-alike coverage frame' do
      # Measured before: dedup kept whichever frame came first in time, so
      # a coverage frame could evict the cue that justified the extraction.
      coverage = Mdai::Frames::Frame.new(path: '/f/1.jpg', seconds: 1, provenance: 'coverage')
      cue = Mdai::Frames::Frame.new(path: '/f/2.jpg', seconds: 2,
                                    provenance: 'cue: as you can see here; visual change 1.30')
      allow(described_class).to receive(:dhash).and_return(0b0000, 0b0001)

      kept = described_class.dedupe([coverage, cue])
      expect(kept.map(&:seconds)).to eq([2])
    end

    it 'keeps frames whose fingerprint could not be computed' do
      frames = [frame(1), frame(2)]
      allow(described_class).to receive(:dhash).and_return(nil, nil)
      expect(described_class.dedupe(frames).size).to eq(2)
    end

    it 'keeps everything when all frames are distinct' do
      frames = [frame(1), frame(2)]
      allow(described_class).to receive(:dhash).and_return(0x0, 0xFFFF_FFFF_FFFF_FFFF)
      expect(described_class.dedupe(frames).size).to eq(2)
    end
  end
end
