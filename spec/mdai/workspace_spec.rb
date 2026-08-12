require 'spec_helper'

RSpec.describe Mdai::Workspace do
  let(:source) { Mdai::Source.new('/tmp/movie.mp4') }
  let(:root) { Dir.mktmpdir }

  after { FileUtils.remove_entry(root) }

  it 'creates the frames and summaries directories' do
    workspace = described_class.new(source, workdir: File.join(root, 'ws'))
    expect(File).to be_directory(workspace.frames_dir)
    expect(File).to be_directory(workspace.summaries_dir)
  end

  it 'defaults under ~/.cache/mdai with the id_slug convention' do
    allow(Dir).to receive(:home).and_return(root)
    workspace = described_class.new(source)
    expect(workspace.dir).to eq(File.join(root, '.cache', 'mdai', "#{source.id}_#{source.slug}"))
  end

  it 'reads, writes and checks artifacts' do
    workspace = described_class.new(source, workdir: File.join(root, 'ws'))
    expect(workspace.exist?('meta.json')).to be(false)
    workspace.write('meta.json', '{}')
    expect(workspace.exist?('meta.json')).to be(true)
    expect(workspace.read('meta.json')).to eq('{}')
  end
end
