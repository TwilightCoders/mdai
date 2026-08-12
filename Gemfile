source 'https://rubygems.org'

gemspec

group :development do
  # Unpublished sibling gem - optional whisper transcript backend.
  gem 'transcriptor', path: '../transcriptor' if File.directory?(File.expand_path('../transcriptor', __dir__))
end
