require 'spec_helper'

RSpec.describe Mdai::Transcript::Parsers::Merged do
  let(:transcript) { described_class.parse(fixture('sample_merged.txt')) }

  it 'parses speaker-attributed lines, skipping empty text' do
    expect(transcript.size).to eq(2)
  end

  it 'captures timestamps, speaker and text' do
    first = transcript.segments.first
    expect(first.start_s).to eq(0.0)
    expect(first.end_s).to eq(1.22)
    expect(first.speaker).to eq('ALEX')
    expect(first.text).to eq('plan but um that would be really nice to know')
  end

  it 'captures the second speaker' do
    expect(transcript.segments[1].speaker).to eq('DALE')
  end
end
