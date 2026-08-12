require 'spec_helper'

RSpec.describe Mdai::Transcript do
  def segment(start_s, end_s, text, speaker = nil)
    described_class::Segment.new(start_s: start_s, end_s: end_s, text: text, speaker: speaker)
  end

  let(:transcript) do
    described_class.new([
                          segment(5.0, 8.5, 'Second line.', 'DALE'),
                          segment(1.0, 4.0, 'Hello there.')
                        ])
  end

  it 'sorts segments by start time' do
    expect(transcript.segments.map(&:text)).to eq(['Hello there.', 'Second line.'])
  end

  it 'knows its duration' do
    expect(transcript.duration_s).to eq(8.5)
  end

  it 'collects unique speakers' do
    expect(transcript.speakers).to eq(['DALE'])
  end

  it 'is enumerable' do
    expect(transcript.map(&:start_s)).to eq([1.0, 5.0])
  end

  describe '#empty?' do
    it 'is true with no segments' do
      expect(described_class.new).to be_empty
    end

    it 'is false with segments' do
      expect(transcript).not_to be_empty
    end
  end

  describe '#slice' do
    it 'selects overlapping segments' do
      expect(transcript.slice(0.0, 4.5).size).to eq(1)
      expect(transcript.slice(3.0, 6.0).size).to eq(2)
      expect(transcript.slice(9.0, 20.0)).to be_empty
    end

    it 'excludes segments touching only the boundary' do
      expect(transcript.slice(4.0, 5.0)).to be_empty
    end
  end

  describe '#dedupe_overlaps' do
    # The exact YouTube auto-caption rolling pattern: each line appears as a
    # short cue, then again as the prefix of the next combined cue.
    let(:rolling) do
      described_class.new([
                            segment(6.0, 9.0, 'the aim of this project was to create a'),
                            segment(6.0, 9.0,
                                    'the aim of this project was to create a simulation of evolution first I'),
                            segment(9.0, 10.0, 'simulation of evolution first I'),
                            segment(9.0, 12.0,
                                    'simulation of evolution first I constructed an environment which I think'),
                            segment(10.0, 12.0, 'constructed an environment which I think'),
                            segment(10.0, 14.0,
                                    'constructed an environment which I think of as the primordial soup the')
                          ])
    end

    it 'flattens rolling captions into a non-redundant stream' do
      deduped = rolling.dedupe_overlaps
      expect(deduped.map(&:text)).to eq([
                                          'the aim of this project was to create a simulation of evolution first I',
                                          'constructed an environment which I think',
                                          'of as the primordial soup the'
                                        ])
    end

    it 'reads back as continuous prose with no repeats' do
      flattened = rolling.dedupe_overlaps.map(&:text).join(' ')
      expect(flattened.scan('simulation of evolution').size).to eq(1)
      expect(flattened.scan('constructed an environment').size).to eq(1)
    end

    it 'leaves non-overlapping transcripts untouched' do
      expect(transcript.dedupe_overlaps.map(&:text)).to eq(['Hello there.', 'Second line.'])
    end

    it 'does not strip coincidental short overlaps' do
      coincidental = described_class.new([
                                           segment(0.0, 2.0, 'we go to the'),
                                           segment(2.0, 4.0, 'the store again')
                                         ])
      expect(coincidental.dedupe_overlaps.map(&:text)).to eq(['we go to the', 'the store again'])
    end

    it 'never merges or strips across speakers' do
      speakers = described_class.new([
                                       segment(0.0, 2.0, 'I think we should go', 'ALEX'),
                                       segment(2.0, 4.0, 'I think we should go now', 'DALE')
                                     ])
      expect(speakers.dedupe_overlaps.map(&:text)).to eq(['I think we should go', 'I think we should go now'])
    end
  end

  describe '#to_prompt_text' do
    it 'renders timestamped lines with speaker prefixes' do
      expect(transcript.to_prompt_text).to eq(
        "[00:00:01] Hello there.\n[00:00:05] DALE: Second line."
      )
    end
  end
end
