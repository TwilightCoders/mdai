require 'open3'

module Mdai
  module Frames
    # Perceptual dedup so a 40-minute talking head cannot burn the whole
    # budget on one face. Difference hash (dHash): downscale to 9x8
    # grayscale, then one bit per horizontal neighbour comparison = 64
    # bits. ffmpeg does the decode and scale, so there is no image-library
    # dependency - we just read 72 raw bytes.
    module Fingerprint
      WIDTH = 9
      HEIGHT = 8
      # Hamming distance at or below this means "the same picture".
      DEFAULT_THRESHOLD = 6

      module_function

      def dhash(image_path)
        argv = ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-i', image_path,
                '-vf', "scale=#{WIDTH}:#{HEIGHT},format=gray", '-f', 'rawvideo', '-pix_fmt', 'gray', '-']
        stdout, _stderr, status = Open3.capture3(*argv)
        return nil unless status.success? && stdout.bytesize >= WIDTH * HEIGHT

        compute(stdout.bytes)
      end

      # Pure: 72 grayscale bytes -> 64-bit hash. Unit tested.
      def compute(bytes)
        hash = 0
        bit = 0
        HEIGHT.times do |row|
          (WIDTH - 1).times do |col|
            left = bytes[(row * WIDTH) + col]
            right = bytes[(row * WIDTH) + col + 1]
            hash |= (1 << bit) if left && right && left > right
            bit += 1
          end
        end
        hash
      end

      def hamming(first, second)
        return Float::INFINITY if first.nil? || second.nil?

        (first ^ second).to_s(2).count('1')
      end

      # Keep ONE frame per visually distinct group - the most valuable one,
      # not merely the earliest. Keeping by time order dropped exactly the
      # transcript-nominated frames whenever a coverage frame happened to
      # come first, discarding the reason the frame was chosen at all.
      # Frames whose hash cannot be computed are always kept: never drop a
      # frame just because fingerprinting failed.
      def dedupe(frames, threshold: DEFAULT_THRESHOLD)
        groups = []
        frames.each do |frame|
          hash = dhash(frame.path)
          group = hash && groups.find { |g| g[:hash] && hamming(g[:hash], hash) <= threshold }
          if group
            group[:members] << frame
          else
            groups << { hash: hash, members: [frame] }
          end
        end

        groups.map { |group| best_of(group[:members]) }.sort_by(&:seconds)
      end

      # Transcript cues outrank visual peaks, which outrank bare coverage;
      # ties break to the earliest frame.
      def best_of(members)
        return members.first if members.size == 1

        members.each_with_index.min_by { |frame, index| [-provenance_rank(frame), index] }.first
      end

      def provenance_rank(frame)
        provenance = frame.provenance.to_s
        rank = 0
        rank += 2 if provenance.include?('cue:')
        rank += 1 if provenance.include?('visual change')
        rank
      end
    end
  end
end
