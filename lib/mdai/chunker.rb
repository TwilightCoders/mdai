require_relative 'chunk'

module Mdai
  # Pure timeline windowing: close a window when it has accumulated
  # frames_per_window frames OR spans window_seconds, whichever first.
  module Chunker
    DEFAULT_WINDOW_SECONDS = 600
    DEFAULT_FRAMES_PER_WINDOW = 20

    module_function

    def chunk(transcript, frames, window_seconds: DEFAULT_WINDOW_SECONDS,
              frames_per_window: DEFAULT_FRAMES_PER_WINDOW)
      total = [frames.map(&:seconds).max || 0.0, transcript&.duration_s || 0.0].max
      return [] if total.zero? && frames.empty? && (transcript.nil? || transcript.empty?)

      windows = build_windows(frames.sort_by(&:seconds), total, window_seconds, frames_per_window)
      windows.each_with_index.map do |(start_s, end_s, window_frames), index|
        Chunk.new(
          index: index,
          start_s: start_s,
          end_s: end_s,
          frames: window_frames,
          transcript: transcript ? transcript.slice(start_s, end_s) : Transcript.new
        )
      end
    end

    def build_windows(frames, total, window_seconds, frames_per_window)
      windows = []
      start_s = 0.0
      pending = frames.dup

      while start_s < total || windows.empty? || !pending.empty?
        window_frames = []
        end_s = [start_s + window_seconds, total].min

        while (frame = pending.first) && frame.seconds < start_s + window_seconds &&
              window_frames.size < frames_per_window
          window_frames << pending.shift
        end

        # Frame cap hit before the time limit: close the window at the last
        # frame (but never collapse to zero width - that would stall the walk).
        if window_frames.size >= frames_per_window &&
           window_frames.last.seconds < end_s && window_frames.last.seconds > start_s
          end_s = window_frames.last.seconds
        end

        windows << [start_s, end_s, window_frames]
        break if end_s >= total && pending.empty?

        start_s = end_s
      end

      windows
    end
  end
end
