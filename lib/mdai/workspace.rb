require 'fileutils'
require 'json'

module Mdai
  # The cached working directory for one source. Stage artifacts live here;
  # their presence PLUS a matching recorded stage config is what makes the
  # pipeline idempotent: change a content-affecting option and only the
  # affected stages re-run. Sweeps delete nothing but mdai's own artifacts
  # (frames/*.jpg, summaries/chunk_*.md, synthesis.md) inside this dir.
  class Workspace
    attr_reader :dir

    # create: false resolves the path without touching the filesystem
    # (read-only consumers like `mdai inspect` must not leave empty trees
    # behind for typo'd inputs).
    def initialize(source, workdir: nil, create: true)
      @dir = workdir || File.join(Dir.home, '.cache', 'mdai', "#{source.id}_#{source.slug}")
      return unless create

      FileUtils.mkdir_p(frames_dir)
      FileUtils.mkdir_p(summaries_dir)
      FileUtils.mkdir_p(prompts_dir)
      FileUtils.mkdir_p(config_dir)
    end

    def frames_dir
      File.join(dir, 'frames')
    end

    def summaries_dir
      File.join(dir, 'summaries')
    end

    # Exact prompts sent to the agent, one file per call - the debug
    # artifact for reviewing and tuning what the model actually sees.
    def prompts_dir
      File.join(dir, 'prompts')
    end

    def config_dir
      File.join(dir, 'config')
    end

    def path(*parts)
      File.join(dir, *parts)
    end

    def exist?(*parts)
      File.exist?(path(*parts))
    end

    def read(*parts)
      File.read(path(*parts))
    end

    def write(name, content)
      File.write(path(name), content)
    end

    # A stage is fresh when the config it was produced with matches the
    # config the current run would use (keys normalized via JSON).
    def stage_fresh?(stage, config)
      config_path = File.join(config_dir, "#{stage}.json")
      File.exist?(config_path) && JSON.parse(File.read(config_path)) == normalize(config)
    end

    def record_stage(stage, config)
      File.write(File.join(config_dir, "#{stage}.json"), JSON.pretty_generate(normalize(config)))
    end

    # Cache invalidation: remove this run's stale frame artifacts so a
    # re-extract reflects exactly the current options.
    def sweep_frames!
      Dir.glob(File.join(frames_dir, '*.jpg')).each { |file| File.delete(file) }
      index = File.join(frames_dir, 'index.json')
      FileUtils.rm_f(index)
    end

    # Cache invalidation: remove stale summaries (including orphans from a
    # previous run that produced more chunks), the prompts that produced
    # them, and the synthesis built on them.
    def sweep_summaries!
      Dir.glob(File.join(summaries_dir, 'chunk_*.md')).each { |file| File.delete(file) }
      Dir.glob(File.join(prompts_dir, '*.txt')).each { |file| File.delete(file) }
      File.delete(path('synthesis.md')) if exist?('synthesis.md')
    end

    private

    def normalize(config)
      JSON.parse(JSON.generate(config))
    end
  end
end
