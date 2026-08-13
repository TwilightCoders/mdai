require 'spec_helper'

RSpec.describe Mdai::Agents::ClaudeCli do
  subject(:agent) { described_class.new(model: 'opus', workspace_dir: '/ws') }

  let(:success) { instance_double(Process::Status, success?: true, exitstatus: 0) }
  let(:failure) { instance_double(Process::Status, success?: false, exitstatus: 1) }

  before { allow(Mdai::Dependencies).to receive(:check!) }

  describe '#argv' do
    it 'builds the headless invocation' do
      expect(agent.argv).to eq(
        ['claude', '-p', '--output-format', 'text', '--allowedTools', 'Read',
         '--model', 'opus', '--add-dir', '/ws']
      )
    end

    it 'omits optional flags when unset' do
      expect(described_class.new.argv).to eq(
        ['claude', '-p', '--output-format', 'text', '--allowedTools', 'Read']
      )
    end

    it 'leaves the sequential invocation untouched' do
      expect(agent.argv).not_to include('--no-session-persistence')
    end

    it 'isolates the session only when asked (concurrent runs)' do
      isolated = described_class.new(isolated_session: true)
      expect(isolated.argv).to include('--no-session-persistence')
    end
  end

  describe '#full_prompt' do
    it 'appends image paths in order' do
      prompt = agent.full_prompt('Describe.', ['/f/a.jpg', '/f/b.jpg'])
      expect(prompt).to include('Describe.')
      expect(prompt).to match(%r{/f/a\.jpg\n/f/b\.jpg})
    end

    it 'passes text-only prompts through' do
      expect(agent.full_prompt('Hi', [])).to eq('Hi')
    end
  end

  describe '#complete' do
    it 'sends the prompt over stdin and returns stdout' do
      expect(agent).to receive(:run_with_timeout)
        .with(['claude', '-p', '--output-format', 'text', '--allowedTools', 'Read',
               '--model', 'opus', '--add-dir', '/ws'],
              %r{Describe\..*/f/a\.jpg}m)
        .and_return(["  the description  \n", '', success])

      result = agent.complete(prompt: 'Describe.', images: ['/f/a.jpg'])
      expect(result).to eq('the description')
    end

    it 'raises AgentError on nonzero exit with stderr' do
      allow(agent).to receive(:run_with_timeout).and_return(['', 'auth expired', failure])
      expect { agent.complete(prompt: 'x') }
        .to raise_error(Mdai::AgentError, /exit 1.*auth expired/m)
    end

    it 'falls back to stdout when the CLI reports failure there' do
      allow(agent).to receive(:run_with_timeout).and_return(['rate limit reached', '', failure])
      expect { agent.complete(prompt: 'x') }
        .to raise_error(Mdai::AgentError, /rate limit reached/)
    end

    it 'says so explicitly when the CLI fails silently' do
      allow(agent).to receive(:run_with_timeout).and_return(['', '', failure])
      expect { agent.complete(prompt: 'x') }
        .to raise_error(Mdai::AgentError, /no output on stdout or stderr/)
    end

    it 'raises AgentError on an empty response' do
      allow(agent).to receive(:run_with_timeout).and_return(["\n", '', success])
      expect { agent.complete(prompt: 'x') }.to raise_error(Mdai::AgentError, /empty/)
    end
  end

  describe '#run_with_timeout' do
    it 'returns output for a process that finishes in time' do
      quick = described_class.new(timeout: 5)
      stdout, _stderr, status = quick.send(:run_with_timeout, %w[echo hi], '')
      expect(stdout).to eq("hi\n")
      expect(status).to be_success
    end

    it 'kills the process and raises after the timeout' do
      impatient = described_class.new(timeout: 0.2)
      expect { impatient.send(:run_with_timeout, %w[sleep 10], '') }
        .to raise_error(Mdai::AgentError, /timed out after 0.2s/)
    end

    it 'emits heartbeat ticks while the child works' do
      ticker = described_class.new(timeout: 5, heartbeat: 0.05)
      allow(Mdai::UI).to receive(:info)

      ticker.send(:run_with_timeout, ['sleep', '0.3'], '')
      expect(Mdai::UI).to have_received(:info).with(/still running/).at_least(:once)
    end

    it 'feeds stdin to the child' do
      quick = described_class.new(timeout: 5)
      stdout, = quick.send(:run_with_timeout, ['cat'], 'piped prompt')
      expect(stdout).to eq('piped prompt')
    end
  end
end
