require 'spec_helper'

RSpec.describe Mdai::Frames::Extractor do
  subject(:extractor) { described_class.new }

  describe '#parse_showinfo' do
    let(:stderr) do
      <<~LOG
        [Parsed_showinfo_1 @ 0x7f8] n:   0 pts:  12800 pts_time:5.12    pos: 1024 fmt:yuv420p
        [Parsed_showinfo_1 @ 0x7f8] n:   1 pts:  64000 pts_time:25.6   pos: 2048 fmt:yuv420p
        frame=    2 fps=0.0 q=3.0 size=    128kB time=00:00:25.60
        [Parsed_showinfo_1 @ 0x7f8] n:   2 pts: 160000 pts_time:64.0   pos: 4096 fmt:yuv420p
      LOG
    end

    it 'extracts ordered pts_time values' do
      expect(extractor.parse_showinfo(stderr)).to eq([5.12, 25.6, 64.0])
    end

    it 'returns empty for unrelated output' do
      expect(extractor.parse_showinfo('frame= 1 fps=0.0')).to eq([])
    end
  end

  describe '#cap_frames' do
    def frame(seconds)
      Mdai::Frames::Frame.new(path: "f#{seconds}.jpg", seconds: seconds)
    end

    it 'returns frames unchanged under the cap' do
      frames = [frame(1), frame(2)]
      expect(extractor.cap_frames(frames, 5)).to eq(frames)
    end

    it 'downsamples uniformly beyond the cap' do
      frames = (0...100).map { |i| frame(i) }
      capped = extractor.cap_frames(frames, 10)
      expect(capped.size).to eq(10)
      expect(capped.first.seconds).to eq(0)
      expect(capped.map(&:seconds)).to eq(capped.map(&:seconds).sort)
    end

    it 'keeps spread roughly even' do
      frames = (0...30).map { |i| frame(i) }
      capped = extractor.cap_frames(frames, 3)
      expect(capped.map(&:seconds)).to eq([0, 10, 20])
    end
  end

  describe '#extract' do
    let(:frames_dir) { Dir.mktmpdir }

    after { FileUtils.remove_entry(frames_dir) }

    it 'renames scene frames to timestamped names and writes the index' do
      allow(Mdai::Dependencies).to receive(:check!)
      # max_frames 8 -> fallback floor is [8/4, 4].max = 4; four scene frames meet it
      extractor_few = described_class.new(max_frames: 8)
      allow(extractor_few).to receive(:run_ffmpeg) do |args|
        raise 'interval pass should not run' unless args.join.include?('select=')

        FileUtils.touch(File.join(frames_dir, 'scene_00001.jpg'))
        FileUtils.touch(File.join(frames_dir, 'scene_00002.jpg'))
        FileUtils.touch(File.join(frames_dir, 'scene_00003.jpg'))
        FileUtils.touch(File.join(frames_dir, 'scene_00004.jpg'))
        "pts_time:1.0\npts_time:2.0\npts_time:3.0\npts_time:4.0\n"
      end

      frames = extractor_few.extract('/tmp/video.mp4', frames_dir, 100.0)
      expect(frames.map(&:seconds)).to eq([1.0, 2.0, 3.0, 4.0])
      expect(File.basename(frames.first.path)).to eq('frame_00000_00001.00.jpg')
      index = JSON.parse(File.read(File.join(frames_dir, 'index.json')))
      expect(index.size).to eq(4)
      expect(index.first['seconds']).to eq(1.0)
    end

    it 'keeps scene frames inside the same hundredth of a second distinct' do
      allow(Mdai::Dependencies).to receive(:check!)
      colliding = described_class.new(max_frames: 8)
      allow(colliding).to receive(:run_ffmpeg) do |_args|
        4.times { |i| FileUtils.touch(File.join(frames_dir, format('scene_%05d.jpg', i + 1))) }
        "pts_time:12.001\npts_time:12.004\npts_time:13.0\npts_time:14.0\n"
      end

      frames = colliding.extract('/tmp/video.mp4', frames_dir, 100.0)
      expect(frames.map(&:path).uniq.size).to eq(4)
      frames.each { |frame| expect(File).to exist(frame.path) }
    end

    it 'falls back to interval sampling when scene detection under-yields' do
      allow(Mdai::Dependencies).to receive(:check!)
      calls = []
      allow(extractor).to receive(:run_ffmpeg) do |args|
        calls << args.join(' ')
        if args.join.include?('select=')
          'pts_time:1.0' # one lonely scene frame, no file: under-yields
        else
          FileUtils.touch(File.join(frames_dir, 'interval_00001.jpg'))
          FileUtils.touch(File.join(frames_dir, 'interval_00002.jpg'))
          ''
        end
      end

      frames = extractor.extract('/tmp/video.mp4', frames_dir, 10.0)
      expect(calls.size).to eq(2)
      expect(calls.last).to include('fps=1/')
      expect(frames.map(&:seconds)).to eq([0.0, 1.0])
    end

    it 'extracts targeted timestamps with one seek each' do
      allow(Mdai::Dependencies).to receive(:check!)
      calls = []
      allow(extractor).to receive(:run_ffmpeg) do |args|
        calls << args
        # simulate ffmpeg writing the requested output file (last arg)
        FileUtils.touch(args.last)
        ''
      end

      frames = extractor.extract_at('/tmp/video.mp4', frames_dir, [42.5, 7.0])
      expect(calls.size).to eq(2)
      expect(calls.first[0..1]).to eq(['-ss', '7.000'])
      expect(frames.map(&:seconds)).to eq([7.0, 42.5])
      expect(File).to exist(File.join(frames_dir, 'index.json'))
    end

    # Real ffmpeg exits NONZERO on a seek at/past the last decodable frame
    # ("Nothing was written into output file"), so the failure must be
    # isolated per timestamp rather than aborting the run.
    it 'skips an unreachable timestamp instead of aborting the whole run' do
      allow(Mdai::Dependencies).to receive(:check!)
      allow(extractor).to receive(:run_ffmpeg) do |args|
        raise Mdai::CommandError.new(args.join(' '), 'Nothing was written into output file') if args[1] == '500.000'

        FileUtils.touch(args.last)
        ''
      end

      frames = extractor.extract_at('/tmp/video.mp4', frames_dir, [10.0, 500.0])
      expect(frames.map(&:seconds)).to eq([10.0])
    end

    it 'formats seek times without scientific notation' do
      allow(Mdai::Dependencies).to receive(:check!)
      calls = []
      allow(extractor).to receive(:run_ffmpeg) do |args|
        calls << args
        FileUtils.touch(args.last)
        ''
      end

      extractor.extract_at('/tmp/video.mp4', frames_dir, [0.00001])
      expect(calls.first[1]).to eq('0.000')
      expect(calls.first[1]).not_to include('e')
    end

    it 'honors an explicit interval without a scene pass' do
      allow(Mdai::Dependencies).to receive(:check!)
      with_interval = described_class.new(interval: 30)
      calls = []
      allow(with_interval).to receive(:run_ffmpeg) do |args|
        calls << args.join(' ')
        FileUtils.touch(File.join(frames_dir, 'interval_00001.jpg'))
        ''
      end

      frames = with_interval.extract('/tmp/video.mp4', frames_dir, 300.0)
      expect(calls.size).to eq(1)
      expect(calls.first).to include('fps=1/30')
      expect(frames.first.seconds).to eq(0.0)
    end
  end
end
