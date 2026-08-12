require 'tmpdir'
require 'fileutils'

require 'mdai'

RSpec.configure do |config|
  config.order = 'random'
  config.filter_run_when_matching :focus
  config.filter_run_excluding :integration unless ENV['MDAI_INTEGRATION']

  config.expect_with :rspec do |expectations|
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end

  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
  end

  config.shared_context_metadata_behavior = :apply_to_host_groups
end

def fixture_path(name)
  File.join(__dir__, 'fixtures', name)
end

def fixture(name)
  File.read(fixture_path(name))
end
