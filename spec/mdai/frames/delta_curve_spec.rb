require 'spec_helper'

RSpec.describe Mdai::Frames::DeltaCurve do
  def curve(pairs)
    described_class.new(pairs.map { |t, score| described_class::Sample.new(t: t, score: score) })
  end

  describe '.parse_scores' do
    # The real scdet line format, verified against ffmpeg 8.1.2.
    let(:stderr) do
      <<~LOG
        [Parsed_scdet_1 @ 0x98904a280] lavfi.scd.score: 0.000, lavfi.scd.time: 0
        [Parsed_scdet_1 @ 0x98904a280] lavfi.scd.score: 1.444, lavfi.scd.time: 0.5
        frame=    3 fps=0.0 q=-0.0 size=N/A time=00:00:01.00
        [Parsed_scdet_1 @ 0x98904a280] lavfi.scd.score: 26.970, lavfi.scd.time: 1
      LOG
    end

    it 'pairs each score with its timestamp' do
      samples = described_class.parse_scores(stderr)
      expect(samples.map(&:t)).to eq([0.0, 0.5, 1.0])
      expect(samples.map(&:score)).to eq([0.0, 1.444, 26.97])
    end

    it 'returns empty for unrelated output' do
      expect(described_class.parse_scores('frame= 1 fps=0.0')).to eq([])
    end
  end

  describe 'persistence' do
    it 'round-trips through json' do
      original = curve([[0.0, 0.1], [1.0, 2.5]])
      restored = described_class.from_json(JSON.parse(JSON.generate(original.to_json_data)))
      expect(restored.samples.map(&:t)).to eq([0.0, 1.0])
      expect(restored.samples.map(&:score)).to eq([0.1, 2.5])
    end
  end

  describe '#peaks' do
    it 'finds peaks that no absolute threshold would catch' do
      # The real-world case: a screencast whose deltas never exceed 1.4,
      # where every scene-detect threshold returns nothing.
      samples = (0..60).map { |i| [i.to_f, 0.05] }
      samples[10] = [10.0, 1.30]
      samples[40] = [40.0, 1.15]
      found = curve(samples).peaks(count: 2)
      expect(found.map(&:t)).to eq([10.0, 40.0])
    end

    it 'spreads selections instead of clustering in one busy passage' do
      samples = (0..100).map { |i| [i.to_f, 0.1] }
      # A cluster of high scores early, one lone peak late.
      [20, 21, 22, 23].each { |i| samples[i] = [i.to_f, 5.0] }
      samples[80] = [80.0, 2.0]
      found = curve(samples).peaks(count: 2)
      expect(found.map(&:t)).to include(80.0)
      expect(found.size).to eq(2)
    end

    it 'ranks by prominence over the local baseline, not absolute height' do
      samples = (0..100).map { |i| [i.to_f, 0.0] }
      # A modest peak on a quiet baseline beats a taller one on a loud plateau.
      (60..100).each { |i| samples[i] = [i.to_f, 9.0] }
      samples[80] = [80.0, 9.4]
      samples[20] = [20.0, 3.0]
      found = curve(samples).peaks(count: 1)
      expect(found.map(&:t)).to eq([20.0])
    end

    it 'returns empty for an empty curve or zero budget' do
      expect(described_class.new.peaks(count: 5)).to eq([])
      expect(curve([[0.0, 1.0], [1.0, 2.0]]).peaks(count: 0)).to eq([])
    end

    it 'never returns more than the budget' do
      samples = (0..200).map { |i| [i.to_f, (i % 3).to_f] }
      expect(curve(samples).peaks(count: 5).size).to be <= 5
    end
  end

  # Each of these reproduces a measured failure of the first implementation.
  describe 'regressions' do
    it 'finds peaks in flat, monotonic and staircase curves' do
      flat = curve((0..100).map { |i| [i.to_f, 0.5] })
      rising = curve((0..100).map { |i| [i.to_f, i * 0.1] })
      falling = curve((0..100).map { |i| [i.to_f, (100 - i) * 0.1] })
      # The shape a screencast makes cutting to a busier scene and staying there.
      staircase = curve((0..100).map { |i| [i.to_f, i < 50 ? 0.1 : 3.0] })

      [flat, rising, falling, staircase].each do |subject|
        expect(subject.peaks(count: 5)).not_to be_empty
      end
    end

    it 'reaches a cut on the very first or very last sample' do
      edges = curve([[0.0, 27.0]] + (1..48).map { |i| [i.to_f, 0.1] } + [[49.0, 27.0]])
      found = edges.peaks(count: 2).map(&:t)
      expect(found).to include(0.0, 49.0)
    end

    it 'fills the requested budget instead of starving on clustered events' do
      # Measured before: six events at 10..60s on a 600s timeline returned
      # ONE peak when five were requested.
      samples = (0..600).map { |i| [i.to_f, 0.05] }
      [10, 20, 30, 40, 50, 60].each { |t| samples[t] = [t.to_f, 5.0] }
      subject = curve(samples)

      expect(subject.peaks(count: 5).size).to eq(5)
      expect(subject.peaks(count: 6).map(&:t)).to include(10.0, 60.0)
    end

    it 'grows monotonically with the budget' do
      samples = (0..600).map { |i| [i.to_f, 0.05] }
      [10, 20, 30, 40, 50, 60].each { |t| samples[t] = [t.to_f, 5.0] }
      subject = curve(samples)

      expect(subject.peaks(count: 8).size).to be >= subject.peaks(count: 6).size
    end

    it 'never snaps a cue backwards past the moment it refers to' do
      # A settled sample BEFORE the cue must not win: the visual being
      # pointed at has not appeared yet.
      subject = curve([[20.0, 0.0], [23.0, 0.02], [24.0, 0.03]])
      expect(subject.settled_near(23.0)).to be >= 23.0
    end
  end

  describe '#settled_near' do
    it 'snaps to the calmest frame in the window' do
      # A transcript cue lands mid-transition at 10.0; 11.0 is settled.
      found = curve([[9.0, 0.2], [10.0, 4.0], [11.0, 0.01], [12.0, 0.5]]).settled_near(10.0, window_s: 2.0)
      expect(found).to eq(11.0)
    end

    it 'prefers the closest when several are equally settled' do
      found = curve([[8.0, 0.0], [11.0, 0.0]]).settled_near(10.0, window_s: 5.0)
      expect(found).to eq(11.0)
    end

    it 'returns the requested time when nothing is nearby' do
      expect(curve([[100.0, 0.0]]).settled_near(10.0, window_s: 2.0)).to eq(10.0)
      expect(described_class.new.settled_near(10.0)).to eq(10.0)
    end
  end

  describe '#energy_between' do
    it 'sums change within the window' do
      subject = curve([[0.0, 1.0], [1.0, 2.0], [2.0, 4.0]])
      expect(subject.energy_between(0.0, 2.0)).to eq(3.0)
      expect(subject.energy_between(5.0, 9.0)).to eq(0.0)
    end
  end

  describe '.scan' do
    it 'builds the downscaled scdet command and parses its output' do
      allow(Mdai::Dependencies).to receive(:check!)
      ok = instance_double(Process::Status, success?: true)
      expect(Open3).to receive(:capture3)
        .with('ffmpeg', '-hide_banner', '-nostats', '-i', '/tmp/v.mp4',
              '-vf', 'fps=2,scale=160:-2,scdet=threshold=0', '-f', 'null', '-')
        .and_return(['', 'lavfi.scd.score: 1.5, lavfi.scd.time: 4', ok])

      result = described_class.scan('/tmp/v.mp4')
      expect(result.samples.map(&:t)).to eq([4.0])
    end
  end
end
