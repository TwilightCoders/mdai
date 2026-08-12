require 'spec_helper'

RSpec.describe Mdai::Transcript::Parsers::VTT do
  let(:transcript) { described_class.parse(fixture('sample.vtt')) }

  it 'parses all cues, skipping NOTE blocks and cue ids' do
    expect(transcript.size).to eq(3)
  end

  it 'parses full-form timestamps' do
    first = transcript.segments.first
    expect(first.start_s).to eq(1.0)
    expect(first.end_s).to eq(4.0)
    expect(first.text).to eq('Hello there.')
  end

  it 'captures voice-tag speakers and joins multi-line cues' do
    second = transcript.segments[1]
    expect(second.speaker).to eq('Dale')
    expect(second.text).to eq('Welcome to the show everyone.')
  end

  it 'parses short-form MM:SS timestamps and strips markup' do
    third = transcript.segments[2]
    expect(third.start_s).to eq(125.5)
    expect(third.end_s).to eq(130.0)
    expect(third.text).to eq('Short-form timestamps work.')
  end
end
