module Mdai
  # Pure timestamp helpers shared by parsers and the renderer.
  # Named Clock (not Time) so bare Time inside the Mdai namespace
  # still resolves to ::Time.
  module Clock
    module_function

    # 3725.5 -> "01:02:06" (rounds to the nearest second; negatives clamp to 0)
    def hhmmss(seconds)
      total = [seconds.to_f.round, 0].max
      format('%02d:%02d:%02d', total / 3600, (total % 3600) / 60, total % 60)
    end

    # "01:02:05.500", "02:05.5", "02:05,500" (SRT) or "125.5" -> seconds (Float)
    def parse_clock(str)
      str = str.strip.tr(',', '.')
      parts = str.split(':').map(&:to_f)
      case parts.length
      when 3 then (parts[0] * 3600) + (parts[1] * 60) + parts[2]
      when 2 then (parts[0] * 60) + parts[1]
      when 1 then parts[0]
      else raise ArgumentError, "Unparseable clock value: #{str.inspect}"
      end
    end
  end
end
