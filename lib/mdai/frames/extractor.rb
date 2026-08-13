require 'open3'
require 'json'
require 'fileutils'
require_relative 'frame'

module Mdai
  module Frames
    # Pulls timestamped frames out of the video with ffmpeg. Scene-change
    # detection by default (most visual information per token); falls back
    # to fixed-interval sampling when scene-detect under-yields or an
    # explicit --interval is given. Frames are downscaled jpegs named
    # frame_<seq>_<zero-padded-seconds>.jpg so chronology survives in
    # filenames and near-simultaneous scene cuts never collide.
    class Extractor
      DEFAULT_SCENE_THRESHOLD = 0.4
      DEFAULT_MAX_FRAMES = 150
      DEFAULT_WIDTH = 768
      JPEG_QUALITY = '3'.freeze

      attr_reader :scene_threshold, :interval, :max_frames, :width

      def initialize(scene_threshold: DEFAULT_SCENE_THRESHOLD, interval: nil,
                     max_frames: DEFAULT_MAX_FRAMES, width: DEFAULT_WIDTH)
        @scene_threshold = scene_threshold
        @interval = interval
        @max_frames = max_frames
        @width = width
      end

      # → [Frame], sorted by time; also writes frames/index.json.
      def extract(video_path, frames_dir, duration_s)
        Dependencies.check!('ffmpeg')
        frames = if interval
                   interval_extract(video_path, frames_dir, duration_s)
                 else
                   scene_with_fallback(video_path, frames_dir, duration_s)
                 end
        frames = cap_frames(frames, max_frames)
        write_index(frames, frames_dir)
        frames
      end

      # Targeted extraction for the transcript-guided strategy: one fast
      # seek per planned timestamp. Seeks past EOF simply yield no file and
      # are dropped. → [Frame]; also writes frames/index.json.
      # Accepts bare timestamps or FusionPlanner candidates (which carry
      # provenance through to the prompts and the final document).
      #
      # A seek at or past the last decodable frame makes ffmpeg exit
      # nonzero ("Nothing was written into output file"), so each seek is
      # isolated: an unreachable moment is skipped, never fatal. One bad
      # timestamp must not destroy a whole run's extraction.
      def extract_at(video_path, frames_dir, moments)
        Dependencies.check!('ffmpeg')
        frames = normalize_moments(moments).each_with_index.filter_map do |(seconds, provenance), index|
          target = File.join(frames_dir, "frame_#{format('%05d', index)}_#{format('%08.2f', seconds)}.jpg")
          seek_frame(video_path, target, seconds, provenance)
        end
        write_index(frames, frames_dir)
        frames
      end

      def seek_frame(video_path, target, seconds, provenance)
        # format, not to_s: Float#to_s emits scientific notation for very
        # small values (1.0e-05), which ffmpeg rejects.
        run_ffmpeg(['-ss', format('%.3f', seconds), '-i', video_path, '-frames:v', '1',
                    '-vf', "scale=#{width}:-2", '-q:v', JPEG_QUALITY, target])
        Frame.new(path: target, seconds: seconds, provenance: provenance) if File.exist?(target)
      rescue CommandError
        UI.debug("no frame available at #{seconds}s; skipping")
        nil
      end

      # → [[seconds, provenance_or_nil], ...] sorted by time
      def normalize_moments(moments)
        moments.map do |moment|
          if moment.respond_to?(:seconds)
            [moment.seconds.to_f, moment.respond_to?(:provenance) ? moment.provenance : nil]
          else
            [moment.to_f, nil]
          end
        end.sort_by(&:first)
      end

      # Public so the pipeline can rewrite the index after dedup.
      def write_index(frames, frames_dir)
        index = frames.map do |frame|
          { 'path' => frame.path, 'seconds' => frame.seconds, 'provenance' => frame.provenance }.compact
        end
        File.write(File.join(frames_dir, 'index.json'), JSON.pretty_generate(index))
      end

      # Pure: showinfo stderr → ordered pts_time floats. Unit tested.
      def parse_showinfo(stderr)
        stderr.scan(/pts_time:\s*([\d.]+)/).map { |(time)| time.to_f }
      end

      # Pure: uniform downsample beyond the cap. Unit tested.
      def cap_frames(frames, cap)
        return frames if frames.size <= cap

        step = frames.size.to_f / cap
        (0...cap).map { |i| frames[(i * step).floor] }
      end

      private

      def scene_with_fallback(video_path, frames_dir, duration_s)
        frames = begin
          scene_extract(video_path, frames_dir)
        rescue CommandError => e
          # ffmpeg exits nonzero when the scene filter selects zero frames;
          # the scene pass is best-effort, so fall through to interval.
          UI.debug("Scene pass failed: #{e.message.lines.first&.strip}")
          []
        end
        floor = [max_frames / 4, 4].max
        if frames.size < floor
          UI.info("Scene detection yielded #{frames.size} frames (< #{floor}); falling back to interval sampling")
          frames = interval_extract(video_path, frames_dir, duration_s)
        end
        frames
      end

      def scene_extract(video_path, frames_dir)
        pattern = File.join(frames_dir, 'scene_%05d.jpg')
        filter = "select='gt(scene,#{scene_threshold})',showinfo,scale=#{width}:-2"
        stderr = run_ffmpeg(['-i', video_path, '-vf', filter, '-fps_mode', 'vfr',
                             '-q:v', JPEG_QUALITY, pattern])
        times = parse_showinfo(stderr)
        adopt_frames(frames_dir, 'scene_*.jpg', times)
      end

      def interval_extract(video_path, frames_dir, duration_s)
        seconds = effective_interval(duration_s)
        pattern = File.join(frames_dir, 'interval_%05d.jpg')
        run_ffmpeg(['-i', video_path, '-vf', "fps=1/#{seconds},scale=#{width}:-2",
                    '-q:v', JPEG_QUALITY, pattern])
        produced = Dir.glob(File.join(frames_dir, 'interval_*.jpg'))
        times = produced.each_index.map { |i| i * seconds.to_f }
        adopt_frames(frames_dir, 'interval_*.jpg', times)
      end

      def effective_interval(duration_s)
        return interval if interval&.positive?
        return 60 unless duration_s&.positive?

        [(duration_s.to_f / max_frames).ceil, 1].max
      end

      # Rename ffmpeg's sequential outputs to timestamped names and build
      # Frame objects. Extra showinfo entries (or missing ones) are tolerated
      # by zipping to the shorter list. The sequence index in the name keeps
      # two scene cuts inside the same hundredth of a second from colliding.
      def adopt_frames(frames_dir, glob, times)
        produced = Dir.glob(File.join(frames_dir, glob))
        produced.zip(times).each_with_index.filter_map do |(path, seconds), index|
          next unless seconds

          target = File.join(frames_dir, "frame_#{format('%05d', index)}_#{format('%08.2f', seconds)}.jpg")
          FileUtils.mv(path, target)
          Frame.new(path: target, seconds: seconds)
        end.sort_by(&:seconds)
      end

      def run_ffmpeg(args)
        argv = ['ffmpeg', '-hide_banner', '-y'] + args
        UI.debug(argv.join(' '))
        _stdout, stderr, status = Open3.capture3(*argv)
        raise CommandError.new(argv.join(' '), stderr) unless status.success?

        stderr
      end
    end
  end
end
