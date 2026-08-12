module Mdai
  class Transcript
    module Parsers
      # WebVTT. Handles HH:MM:SS.mmm and MM:SS.mmm timestamps, cue ids,
      # NOTE/STYLE blocks, and <v Speaker> voice tags.
      module VTT
        TIMING = /\A((?:\d{1,2}:)?\d{1,2}:\d{2}[.,]\d{1,3})\s+-->\s+((?:\d{1,2}:)?\d{1,2}:\d{2}[.,]\d{1,3})/
        VOICE_TAG = %r{<v(?:\.[^\s>]+)?\s+([^>]+)>(.*?)(?:</v>|\z)}m

        module_function

        def parse(content)
          segments = []
          current = nil
          skipping_block = false

          content.each_line do |line|
            line = line.chomp.sub("\u{FEFF}", '')

            if line.strip.empty?
              segments << current if current
              current = nil
              skipping_block = false
              next
            end

            next if skipping_block
            next if line.start_with?('WEBVTT')

            if line.start_with?('NOTE', 'STYLE', 'REGION')
              skipping_block = true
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
              append_text(current, line)
            end
            # else: cue identifier line - ignored
          end

          segments << current if current
          Transcript.new(segments.reject { |s| s.text.empty? })
        end

        def append_text(segment, line)
          if (voice = line.match(VOICE_TAG))
            segment.speaker ||= voice[1].strip
            line = voice[2]
          end
          text = strip_tags(line).strip
          return if text.empty?

          segment.text = [segment.text, text].reject(&:empty?).join(' ')
        end

        def strip_tags(text)
          text.gsub(/<[^>]+>/, '')
        end
      end
    end
  end
end
