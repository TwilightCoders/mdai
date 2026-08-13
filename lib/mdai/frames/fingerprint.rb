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

      # Keep the first frame of each visually distinct group, preserving
      # order. Frames whose hash cannot be computed are always kept - we
      # never drop a frame just because fingerprinting failed.
      def dedupe(frames, threshold: DEFAULT_THRESHOLD)
        kept = []
        hashes = []
        frames.each do |frame|
          hash = dhash(frame.path)
          if hash && hashes.any? { |seen| hamming(seen, hash) <= threshold }
            UI.debug("dropping near-duplicate frame at #{frame.seconds}s")
            next
          end

          hashes << hash if hash
          kept << frame
        end
        kept
      end
    end
  end
end
