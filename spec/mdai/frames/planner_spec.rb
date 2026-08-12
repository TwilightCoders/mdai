require 'spec_helper'

RSpec.describe Mdai::Frames::Planner do
  subject(:planner) { described_class.new(agent: agent, max_frames: 5) }

  let(:agent) { Mdai::Agents::Fake.new }

  describe '#parse_plan' do
    it 'parses the canonical JSON object' do
      text = '{"timestamps": [{"seconds": 12.5, "reason": "as you can see here"}, {"seconds": 80, "reason": "chart"}]}'
      plan = planner.parse_plan(text, 100.0)
      expect(plan).to eq([
                           { seconds: 12.5, reason: 'as you can see here' },
                           { seconds: 80.0, reason: 'chart' }
                         ])
    end

    it 'tolerates prose and code fences around the JSON' do
      text = "Sure! Here you go:\n```json\n{\"timestamps\": [{\"seconds\": 3, \"reason\": \"intro\"}]}\n```"
      expect(planner.parse_plan(text, 100.0).map { |e| e[:seconds] }).to eq([3.0])
    end

    it 'accepts a bare array of numbers' do
      expect(planner.parse_plan('[5, 10, 15]', 100.0).map { |e| e[:seconds] }).to eq([5.0, 10.0, 15.0])
    end

    it 'drops out-of-range, duplicate and non-numeric entries' do
      text = '{"timestamps": [{"seconds": -1}, {"seconds": 10}, {"seconds": 10}, ' \
             '{"seconds": 999}, {"seconds": "soon"}]}'
      expect(planner.parse_plan(text, 100.0).map { |e| e[:seconds] }).to eq([10.0])
    end

    it 'caps at max_frames keeping chronological order' do
      text = "{\"timestamps\": [#{(1..20).map { |i| "{\"seconds\": #{i}}" }.join(',')}]}"
      plan = planner.parse_plan(text, 100.0)
      expect(plan.size).to eq(5)
      expect(plan.map { |e| e[:seconds] }).to eq([1.0, 2.0, 3.0, 4.0, 5.0])
    end

    it 'returns empty for junk' do
      expect(planner.parse_plan('I cannot help with that.', 100.0)).to eq([])
      expect(planner.parse_plan('{broken json', 100.0)).to eq([])
    end
  end

  describe '#plan' do
    let(:transcript) do
      Mdai::Transcript.new([
                             Mdai::Transcript::Segment.new(start_s: 1.0, end_s: 4.0,
                                                           text: 'As you can see here.', speaker: nil)
                           ])
    end

    it 'asks the agent and parses the response' do
      planned = described_class.new(
        agent: Mdai::Agents::Fake.new(responses: ['{"timestamps": [{"seconds": 2, "reason": "deixis"}]}']),
        max_frames: 5
      ).plan(transcript, 100.0)
      expect(planned.map { |e| e[:seconds] }).to eq([2.0])
    end

    it 'returns empty when the agent fails' do
      failing = Mdai::Agents::Fake.new
      allow(failing).to receive(:complete).and_raise(Mdai::AgentError, 'boom')
      expect(described_class.new(agent: failing).plan(transcript, 100.0)).to eq([])
    end
  end
end
