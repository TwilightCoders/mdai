require 'digest'
require 'uri'
require 'open3'

module Mdai
  # Input classification + identity. The (id, slug) pair names the cache
  # workspace, mirroring transcriptor's "<md5-8>_<name>" convention.
  class Source
    attr_reader :input

    def initialize(input)
      @input = input.to_s
    end

    def url?
      input.match?(%r{\Ahttps?://}i)
    end

    def file?
      !url?
    end

    def exist?
      url? || File.exist?(input)
    end

    def id
      Digest::MD5.hexdigest(input)[0..7]
    end

    def title
      if url?
        slug.tr('_', ' ').strip
      else
        File.basename(input, '.*')
      end
    end

    # The real title of a URL source via yt-dlp (metadata-only call);
    # nil when yt-dlp is missing or the lookup fails.
    def remote_title
      return nil unless url? && Dependencies.available?('yt-dlp')

      stdout, _stderr, status = Open3.capture3('yt-dlp', '--print', 'title', '--skip-download', input)
      fetched = stdout.strip
      status.success? && !fetched.empty? ? fetched : nil
    rescue SystemCallError, IOError
      # spawn/pipe failure - the title is best-effort, fall back to the slug
      nil
    end

    def slug
      base = if url?
               uri = URI.parse(input)
               [uri.host, File.basename(uri.path.to_s)].compact.reject(&:empty?).join('_')
             else
               File.basename(input, '.*')
             end
      sanitize(base)
    rescue URI::InvalidURIError
      # Non-ASCII URLs land here (URI.parse is ASCII-only); strip the scheme
      # so the host/path survive into the slug.
      sanitize(input.sub(%r{\Ahttps?://}i, ''))
    end

    private

    # Unicode-aware: international titles/hosts keep their characters
    # instead of collapsing to underscores.
    def sanitize(str)
      str.gsub(/[^\p{Alnum}]+/, '_').gsub(/\A_+|_+\z/, '')[0, 48]
    end
  end
end
