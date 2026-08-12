require_relative 'lib/mdai/version'

Gem::Specification.new do |spec|
  spec.name          = 'mdai'
  spec.version       = Mdai::VERSION
  spec.authors       = ['Dale Stevens']
  spec.email         = ['dale@twilightcoders.net']

  spec.summary       = 'Markdown for AI - turn a movie into one dense, agent-friendly markdown brief'
  spec.description   = 'Takes a movie (URL or local file), pulls the transcript and timestamped frames, ' \
                       'feeds them through a vision-capable AI agent, and emits a single comprehensive ' \
                       'markdown document optimized for consumption by other AI agents.'
  spec.homepage      = 'https://github.com/TwilightCoders/mdai'
  spec.license       = 'MIT'

  spec.metadata = {
    'allowed_push_host' => 'https://rubygems.org',
    'homepage_uri' => spec.homepage,
    'source_code_uri' => 'https://github.com/TwilightCoders/mdai',
    'changelog_uri' => 'https://github.com/TwilightCoders/mdai/blob/main/CHANGELOG.md',
    'bug_tracker_uri' => 'https://github.com/TwilightCoders/mdai/issues',
    'rubygems_mfa_required' => 'true'
  }

  spec.files         = Dir['CHANGELOG.md', 'README.md', 'LICENSE.txt', 'lib/**/*', 'bin/*']
  spec.bindir        = 'bin'
  spec.executables   = ['mdai']
  spec.require_paths = ['lib']

  spec.required_ruby_version = '>= 3.1'

  spec.add_development_dependency 'bundler', '>= 2.0'
  spec.add_development_dependency 'pry-byebug', '~> 3'
  spec.add_development_dependency 'rake', '~> 13.0'
  spec.add_development_dependency 'rspec', '~> 3.0'
  spec.add_development_dependency 'rubocop', '~> 1.50'
end
