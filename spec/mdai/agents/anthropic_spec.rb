require 'spec_helper'

RSpec.describe Mdai::Agents::Anthropic do
  subject(:agent) { described_class.new(api_key: 'test-key', max_retries: 2) }

  def http_response(code, body, headers = {})
    instance_double(Net::HTTPResponse, code: code.to_s, body: body).tap do |response|
      allow(response).to receive(:[]) { |key| headers[key] }
    end
  end

  def success_response(text)
    http_response(200, JSON.generate({ 'content' => [{ 'type' => 'text', 'text' => text }] }))
  end

  describe '#complete' do
    it 'requires an API key' do
      keyless = described_class.new(api_key: nil)
      expect { keyless.complete(prompt: 'x') }.to raise_error(Mdai::AgentError, /ANTHROPIC_API_KEY/)
    end

    it 'extracts text from a successful response' do
      allow(agent).to receive(:perform_request).and_return(success_response('hello'))
      expect(agent.complete(prompt: 'x')).to eq('hello')
    end

    it 'retries retryable statuses then succeeds' do
      allow(agent).to receive(:sleep)
      allow(agent).to receive(:perform_request).and_return(
        http_response(429, '{"error":{"message":"rate limited"}}', { 'retry-after' => '0.01' }),
        http_response(529, '{"error":{"message":"overloaded"}}'),
        success_response('finally')
      )
      expect(agent.complete(prompt: 'x')).to eq('finally')
      expect(agent).to have_received(:perform_request).exactly(3).times
    end

    it 'gives up after max retries' do
      allow(agent).to receive(:sleep)
      allow(agent).to receive(:perform_request)
        .and_return(http_response(429, '{"error":{"message":"rate limited"}}'))
      expect { agent.complete(prompt: 'x') }.to raise_error(Mdai::AgentError, /429/)
    end

    it 'does not retry non-retryable errors' do
      allow(agent).to receive(:perform_request)
        .and_return(http_response(400, '{"error":{"message":"bad request"}}'))
      expect { agent.complete(prompt: 'x') }.to raise_error(Mdai::AgentError, /400.*bad request/)
      expect(agent).to have_received(:perform_request).once
    end
  end

  describe 'stop_reason guarding' do
    it 'raises on max_tokens truncation instead of caching a partial response' do
      truncated = http_response(200, JSON.generate(
                                       { 'stop_reason' => 'max_tokens',
                                         'content' => [{ 'type' => 'text', 'text' => 'cut off mid-' }] }
                                     ))
      allow(agent).to receive(:perform_request).and_return(truncated)
      expect { agent.complete(prompt: 'x') }.to raise_error(Mdai::AgentError, /truncated at max_tokens/)
    end

    it 'raises a clear error on refusal' do
      refused = http_response(200, JSON.generate(
                                     { 'stop_reason' => 'refusal',
                                       'stop_details' => { 'explanation' => 'nope' }, 'content' => [] }
                                   ))
      allow(agent).to receive(:perform_request).and_return(refused)
      expect { agent.complete(prompt: 'x') }.to raise_error(Mdai::AgentError, /refused.*nope/)
    end

    it 'accepts end_turn responses' do
      ok = http_response(200, JSON.generate(
                                { 'stop_reason' => 'end_turn',
                                  'content' => [{ 'type' => 'text', 'text' => 'done' }] }
                              ))
      allow(agent).to receive(:perform_request).and_return(ok)
      expect(agent.complete(prompt: 'x')).to eq('done')
    end
  end

  describe '#request_body' do
    it 'attaches base64 image blocks before the text block' do
      Dir.mktmpdir do |dir|
        image = File.join(dir, 'frame_00001.00.jpg')
        File.binwrite(image, "\xFF\xD8\xFF fakejpeg")

        body = agent.request_body('describe', [image])
        content = body[:messages].first[:content]
        expect(content.first[:type]).to eq('image')
        expect(content.first[:source][:media_type]).to eq('image/jpeg')
        expect(content.first[:source][:data].unpack1('m0')).to start_with("\xFF\xD8\xFF".b)
        expect(content.last).to eq({ type: 'text', text: 'describe' })
      end
    end

    it 'uses the cost-aware default model' do
      body = agent.request_body('x', [])
      expect(body[:model]).to eq('claude-sonnet-4-6')
    end
  end
end
