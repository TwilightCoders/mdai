module Mdai
  class Transcript
    module Parsers
      # transcriptor's diarized merge output, one segment per line:
      #   "0.00 - 1.22 → ALEX | plan but um that would be really nice"
      # (em-dash arrow + pipe; format from transcriptor's Merger#merge_with_ruby)
      module Merged
        LINE = /\A([\d.]+)\s*-\s*([\d.]+)\s*→\s*([^|]+?)\s*\|\s*(.*)\z/

        module_function

        def parse(content)
          segments = content.each_line.filter_map do |line|
            match = line.chomp.match(LINE)
            next unless match
            next if match[4].strip.empty?

            Segment.new(
              start_s: match[1].to_f,
              end_s: match[2].to_f,
              text: match[4].strip,
              speaker: match[3].strip
            )
          end
          Transcript.new(segments)
        end
      end
    end
  end
end
