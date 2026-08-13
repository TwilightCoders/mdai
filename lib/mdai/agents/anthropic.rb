require 'net/http'
require 'json'
require 'uri'
require_relative 'base'

module Mdai
  module Agents
    # Anthropic Messages API over plain net/http (no SDK dependency).
    # Images go up as base64 jpeg blocks, in chronological order, ahead of
    # the text block. Retries 429/5xx/529 with exponential backoff,
    # honoring Retry-After when present.
    class Anthropic < Base
      API_URL = 'https://api.anthropic.com/v1/messages'.freeze
      API_VERSION = '2023-06-01'.freeze
      DEFAULT_MODEL = 'claude-sonnet-5'.freeze
      RETRYABLE = [429, 500, 502, 503, 529].freeze

      attr_reader :model, :max_tokens, :max_retries

      # **_opts swallows uniform factory kwargs this transport has no use for
      # (workspace_dir: is only meaningful to the CLI adapter).
      # max_tokens caps thinking AND response text together, and current
      # models think by default - 8192 truncated mid-answer. A long
      # single-pass timeline can still exceed this; --max-output-tokens
      # raises it, and guard_stop_reason fails loudly rather than caching
      # a truncated document.
      def initialize(model: nil, api_key: ENV.fetch('ANTHROPIC_API_KEY', nil),
                     max_tokens: 32_000, max_retries: 5, **_opts)
        super()
        @model = model || DEFAULT_MODEL
        @api_key = api_key
        @max_tokens = max_tokens
        @max_retries = max_retries
      end

      def complete(prompt:, images: [])
        raise AgentError, 'ANTHROPIC_API_KEY is not set' if @api_key.nil? || @api_key.empty?

        body = request_body(prompt, images)
        response = post_with_retries(body)
        extract_text(response)
      end

      def request_body(prompt, images)
        content = images.map { |path| image_block(path) }
        content << { type: 'text', text: prompt }
        {
          model: model,
          max_tokens: max_tokens,
          messages: [{ role: 'user', content: content }]
        }
      end

      private

      def image_block(path)
        {
          type: 'image',
          source: {
            type: 'base64',
            media_type: 'image/jpeg',
            # strict base64 via pack - the base64 gem left default gems in 3.4
            data: [File.binread(path)].pack('m0')
          }
        }
      end

      def post_with_retries(body)
        attempts = 0
        loop do
          attempts += 1
          response = perform_request(body)
          status = response.code.to_i
          return response if status == 200

          unless RETRYABLE.include?(status) && attempts <= max_retries
            raise AgentError, "Anthropic API error #{status}: #{error_message(response)}"
          end

          delay = retry_delay(response, attempts)
          UI.info("Anthropic API #{status}; retrying in #{delay.round(1)}s (attempt #{attempts}/#{max_retries})")
          sleep(delay)
        end
      end

      def perform_request(body)
        uri = URI(API_URL)
        request = Net::HTTP::Post.new(uri)
        request['x-api-key'] = @api_key
        request['anthropic-version'] = API_VERSION
        request['content-type'] = 'application/json'
        request.body = JSON.generate(body)
        Net::HTTP.start(uri.host, uri.port, use_ssl: true, read_timeout: 600) do |http|
          http.request(request)
        end
      end

      def retry_delay(response, attempts)
        retry_after = response['retry-after']&.to_f
        return retry_after if retry_after&.positive?

        (2**attempts) + rand
      end

      def extract_text(response)
        payload = JSON.parse(response.body)
        guard_stop_reason(payload)
        text = Array(payload['content']).select { |block| block['type'] == 'text' }
                                        .map { |block| block['text'] }.join
        raise AgentError, 'Anthropic API returned no text content' if text.empty?

        text
      end

      # A truncated or refused response must never be cached as a valid
      # summary - fail loudly instead.
      def guard_stop_reason(payload)
        case payload['stop_reason']
        when 'max_tokens'
          raise AgentError, "Anthropic response truncated at max_tokens (#{max_tokens}); " \
                            'raise max_tokens or reduce chunk size'
        when 'refusal'
          explanation = payload.dig('stop_details', 'explanation')
          raise AgentError, "Anthropic model refused the request#{": #{explanation}" if explanation}"
        end
      end

      def error_message(response)
        JSON.parse(response.body).dig('error', 'message') || response.body[0, 200]
      rescue JSON::ParserError
        response.body.to_s[0, 200]
      end
    end
  end
end
