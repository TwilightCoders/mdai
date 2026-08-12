require 'spec_helper'

RSpec.describe Mdai::Chunker do
  def frame(seconds)
    Mdai::Frames::Frame.new(path: "frame_#{seconds}.jpg", seconds: seconds)
  end

  def segment(start_s, end_s, text = 'words')
    Mdai::Transcript::Segment.new(start_s: start_s, end_s: end_s, text: text, speaker: nil)
  end

  let(:transcript) do
    Mdai::Transcript.new([segment(0.0, 300.0), segment(300.0, 900.0), segment(900.0, 1500.0)])
  end

  it 'returns no chunks for empty inputs' do
    expect(described_class.chunk(Mdai::Transcript.new, [])).to eq([])
    expect(described_class.chunk(nil, [])).to eq([])
  end

  it 'produces a single chunk for a single frame' do
    chunks = described_class.chunk(nil, [frame(10.0)])
    expect(chunks.size).to eq(1)
    expect(chunks.first.frames.map(&:seconds)).to eq([10.0])
  end

  it 'closes windows at the time limit' do
    frames = [frame(10.0), frame(700.0), frame(1300.0)]
    chunks = described_class.chunk(transcript, frames, window_seconds: 600)
    expect(chunks.size).to eq(3)
    expect(chunks.map(&:start_s)).to eq([0.0, 600.0, 1200.0])
    expect(chunks.map { |c| c.frames.size }).to eq([1, 1, 1])
  end

  it 'closes windows early at the frame cap' do
    frames = (1..6).map { |i| frame(i * 10.0) } + [frame(500.0)]
    chunks = described_class.chunk(transcript, frames, window_seconds: 600, frames_per_window: 6)
    expect(chunks.first.end_s).to eq(60.0)
    expect(chunks.first.frames.size).to eq(6)
    expect(chunks[1].frames.map(&:seconds)).to include(500.0)
  end

  it 'slices the transcript per window' do
    frames = [frame(10.0), frame(700.0), frame(1300.0)]
    chunks = described_class.chunk(transcript, frames, window_seconds: 600)
    expect(chunks[0].transcript.size).to eq(2)
    expect(chunks[1].transcript.size).to eq(2)
    expect(chunks[2].transcript.size).to eq(1)
  end

  it 'handles frames beyond the transcript end' do
    chunks = described_class.chunk(Mdai::Transcript.new([segment(0.0, 50.0)]), [frame(10.0), frame(900.0)])
    expect(chunks.last.frames.map(&:seconds)).to include(900.0)
    expect(chunks.last.transcript).to be_empty
  end

  it 'covers transcript that extends past the last frame' do
    chunks = described_class.chunk(transcript, [frame(10.0)], window_seconds: 600)
    expect(chunks.map(&:end_s).max).to eq(1500.0)
  end

  it 'does not stall when all frames share a timestamp' do
    frames = Array.new(5) { frame(0.0) }
    chunks = described_class.chunk(nil, frames, frames_per_window: 2)
    expect(chunks.flat_map(&:frames).size).to eq(5)
  end

  it 'indexes chunks sequentially' do
    frames = [frame(10.0), frame(700.0)]
    chunks = described_class.chunk(transcript, frames, window_seconds: 600)
    expect(chunks.map(&:index)).to eq((0...chunks.size).to_a)
  end
end
