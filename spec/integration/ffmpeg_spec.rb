require 'spec_helper'
require 'open3'

# Opt-in: MDAI_INTEGRATION=1 bundle exec rspec --tag integration
# Generates a tiny synthetic clip with ffmpeg's lavfi sources and runs the
# real frame extractor against it.
RSpec.describe 'ffmpeg integration', :integration do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  let(:clip) do
    path = File.join(@dir, 'clip.mp4')
    # 12s of colored test pattern at 320x240 - tiny and fast to generate.
    system('ffmpeg', '-hide_banner', '-y', '-f', 'lavfi', '-i', 'testsrc=duration=12:size=320x240:rate=10',
           '-pix_fmt', 'yuv420p', path, out: File::NULL, err: File::NULL) or raise 'ffmpeg clip generation failed'
    path
  end

  it 'probes duration' do
    expect(Mdai::Probe.duration(clip)).to be_within(0.5).of(12.0)
  end

  it 'extracts interval frames with recoverable timestamps' do
    frames_dir = File.join(@dir, 'frames')
    FileUtils.mkdir_p(frames_dir)

    extractor = Mdai::Frames::Extractor.new(interval: 4, width: 320)
    frames = extractor.extract(clip, frames_dir, 12.0)

    expect(frames.size).to eq(3)
    expect(frames.map(&:seconds)).to eq([0.0, 4.0, 8.0])
    frames.each { |frame| expect(File).to exist(frame.path) }
    expect(File).to exist(File.join(frames_dir, 'index.json'))
  end

  it 'falls back to interval sampling when scene detection finds nothing' do
    frames_dir = File.join(@dir, 'frames_scene')
    FileUtils.mkdir_p(frames_dir)

    # testsrc has no hard cuts, so scene-detect under-yields and the
    # extractor falls back to interval sampling.
    extractor = Mdai::Frames::Extractor.new(max_frames: 12, width: 320)
    frames = extractor.extract(clip, frames_dir, 12.0)

    expect(frames).not_to be_empty
    expect(frames.map(&:seconds)).to eq(frames.map(&:seconds).sort)
  end
end
