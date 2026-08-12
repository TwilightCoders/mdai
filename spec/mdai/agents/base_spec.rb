require 'spec_helper'

RSpec.describe Mdai::Agents::Base do
  describe '.build' do
    it 'defaults to the claude CLI adapter' do
      expect(described_class.build(nil)).to be_a(Mdai::Agents::ClaudeCli)
    end

    it 'builds each registered adapter' do
      expect(described_class.build('claude-cli')).to be_a(Mdai::Agents::ClaudeCli)
      expect(described_class.build('anthropic', api_key: 'k')).to be_a(Mdai::Agents::Anthropic)
      expect(described_class.build('fake')).to be_a(Mdai::Agents::Fake)
    end

    it 'rejects unknown agents' do
      expect { described_class.build('skynet') }.to raise_error(ArgumentError, /skynet/)
    end
  end
end
