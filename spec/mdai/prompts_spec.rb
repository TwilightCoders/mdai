require 'spec_helper'

RSpec.describe Mdai::Prompts do
  let(:transcript) do
    Mdai::Transcript.new([
                           Mdai::Transcript::Segment.new(start_s: 5.0, end_s: 8.0, text: 'Hello.', speaker: 'DALE')
                         ])
  end

  let(:chunk) do
    Mdai::Chunk.new(index: 0, start_s: 0.0, end_s: 600.0,
                    frames: [Mdai::Frames::Frame.new(path: '/ws/frames/frame_00010.jpg', seconds: 10.0)],
                    transcript: transcript)
  end

  describe '.describe_chunk' do
    it 'includes the window, frame timestamps and transcript' do
      prompt = described_class.describe_chunk(chunk)
      expect(prompt).to include('00:00:00-00:10:00')
      expect(prompt).to include('1 frames from this window')
      expect(prompt).to include('00:00:10')
      expect(prompt).to include('[00:00:05] DALE: Hello.')
      expect(prompt).to include('**Carry-forward:**')
    end

    it 'threads the prior summary through' do
      prompt = described_class.describe_chunk(chunk, prior_summary: 'Previously, on mdai...')
      expect(prompt).to include('Previously, on mdai...')
    end

    it 'falls back to frames-only language without a transcript' do
      bare = Mdai::Chunk.new(index: 0, start_s: 0.0, end_s: 60.0, frames: [], transcript: Mdai::Transcript.new)
      prompt = described_class.describe_chunk(bare)
      expect(prompt).to include('No transcript is available')
    end
  end

  describe '.synthesize' do
    it 'includes metadata and all chunk summaries' do
      metadata = Mdai::Metadata.new(title: 'Test Movie', duration_s: 3600, transcript_source: 'embedded')
      prompt = described_class.synthesize(['summary one', 'summary two'], metadata)
      expect(prompt).to include('Test Movie')
      expect(prompt).to include('01:00:00')
      expect(prompt).to include('summary one')
      expect(prompt).to include('summary two')
      expect(prompt).to include('## Overview')
      expect(prompt).to include('## Characters & Speakers')
      expect(prompt).to include('## Timeline')
    end
  end
end
