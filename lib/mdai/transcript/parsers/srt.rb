module Mdai
  class Transcript
    module Parsers
      # SubRip. Numbered cues, HH:MM:SS,mmm timestamps, multi-line text.
      module SRT
        TIMING = /\A(\d{1,2}:\d{2}:\d{2}[,.]\d{1,3})\s+-->\s+(\d{1,2}:\d{2}:\d{2}[,.]\d{1,3})/

        module_function

        def parse(content)
          segments = []
          current = nil

          content.each_line do |line|
            line = line.chomp.sub("\u{FEFF}", '')

            if line.strip.empty?
              segments << current if current
              current = nil
              next
            end

            if (match = line.match(TIMING))
              current = Segment.new(
                start_s: Clock.parse_clock(match[1]),
                end_s: Clock.parse_clock(match[2]),
                text: '',
                speaker: nil
              )
            elsif current
              text = line.gsub(/<[^>]+>/, '').strip
              current.text = [current.text, text].reject(&:empty?).join(' ') unless text.empty?
            end
            # else: cue number line - ignored
          end

          segments << current if current
          Transcript.new(segments.reject { |s| s.text.empty? })
        end
      end
    end
  end
end
