require_relative 'parsers/vtt'
require_relative 'parsers/srt'
require_relative 'parsers/merged'

module Mdai
  class Transcript
    # Format sniffing + dispatch. Accepts a path or raw content.
    module Parsers
      module_function

      def parse_file(path)
        content = File.read(path, encoding: 'UTF-8')
        parser_for(content, extension: File.extname(path)).parse(content)
      end

      def parse(content)
        parser_for(content).parse(content)
      end

      def parser_for(content, extension: nil)
        case extension&.downcase
        when '.vtt' then return VTT
        when '.srt' then return SRT
        end

        sample = content[0, 2000].to_s
        return VTT if sample.include?('WEBVTT')

        # Merged/SRT line patterns are \A-anchored: test per line, not whole-string.
        lines = sample.lines.map(&:chomp).reject(&:empty?)
        return Merged if lines.any? { |line| line.match?(Merged::LINE) }
        return SRT if lines.any? { |line| line.match?(SRT::TIMING) }

        VTT
      end
    end
  end
end
