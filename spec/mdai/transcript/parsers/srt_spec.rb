require 'spec_helper'

RSpec.describe Mdai::Transcript::Parsers::SRT do
  let(:transcript) { described_class.parse(fixture('sample.srt')) }

  it 'parses numbered cues' do
    expect(transcript.size).to eq(2)
  end

  it 'parses comma-millisecond timestamps' do
    first = transcript.segments.first
    expect(first.start_s).to eq(1.0)
    expect(first.end_s).to eq(4.0)
    expect(first.text).to eq('Hello there.')
  end

  it 'joins multi-line text and strips markup' do
    second = transcript.segments[1]
    expect(second.end_s).to eq(8.5)
    expect(second.text).to eq('Multi-line text joined.')
  end
end
