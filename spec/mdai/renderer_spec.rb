require 'spec_helper'

RSpec.describe Mdai::Renderer do
  let(:transcript) do
    Mdai::Transcript.new([
                           Mdai::Transcript::Segment.new(start_s: 1.0, end_s: 4.0, text: 'Hello there.', speaker: nil),
                           Mdai::Transcript::Segment.new(start_s: 5.0, end_s: 8.5, text: 'Second line.',
                                                         speaker: 'DALE')
                         ])
  end

  let(:metadata) do
    Mdai::Metadata.new(
      title: 'Test Movie', source: '/tmp/test.mp4', duration_s: 125.5,
      generated_at: '2026-06-05T12:00:00Z', agent: 'fake', model: 'test-model',
      frame_count: 3, transcript_source: 'embedded'
    )
  end

  let(:body) do
    <<~BODY
      ## Overview

      A test movie about testing.

      ## Timeline

      ### [00:00:00-00:02:06] The whole thing
      **Visual:** Test patterns.
      **Dialogue:** Hello there.
    BODY
  end

  it 'matches the golden document' do
    expected = fixture('expected_document.md').gsub('{{VERSION}}', Mdai::VERSION)
    expect(described_class.render(metadata, body, transcript)).to eq(expected)
  end

  context 'with no transcript' do
    let(:metadata_none) { metadata.tap { |m| m.transcript_source = 'none' } }

    it 'includes the warning and omits the appendix' do
      doc = described_class.render(metadata_none, body, nil)
      expect(doc).to include('## Warning')
      expect(doc).to include('frames only')
      expect(doc).not_to include('## Full Transcript')
    end
  end

  describe '.yaml_value' do
    it 'leaves simple values bare' do
      expect(described_class.yaml_value('Test Movie')).to eq('Test Movie')
    end

    it 'quotes values with special characters' do
      expect(described_class.yaml_value('a: b')).to eq('"a: b"')
      expect(described_class.yaml_value('http://x')).to eq('"http://x"')
    end

    it 'quotes empty values' do
      expect(described_class.yaml_value('')).to eq('""')
    end

    it 'escapes embedded quotes' do
      expect(described_class.yaml_value('say "hi": ok')).to eq('"say \\"hi\\": ok"')
    end

    it 'quotes and escapes newlines so values stay on one line' do
      expect(described_class.yaml_value("Line one\nLine two")).to eq('"Line one\\nLine two"')
      expect(described_class.yaml_value("a\tb\rc")).to eq('"a\\tb\\rc"')
    end

    it 'keeps frontmatter parseable for newline-bearing titles' do
      require 'yaml'
      evil = metadata.tap { |m| m.title = "My Movie\ninjected: yes" }
      frontmatter = described_class.frontmatter(evil)
      parsed = YAML.safe_load(frontmatter.delete_prefix("---\n").delete_suffix('---'),
                              permitted_classes: [Time, Date])
      expect(parsed['title']).to eq("My Movie\ninjected: yes")
      expect(parsed).not_to have_key('injected')
    end
  end
end
