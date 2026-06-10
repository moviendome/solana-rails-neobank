ENV["RAILS_ENV"] ||= "test"

# Tests never hit a real SDP stack: Sdp.client is built from these and all
# HTTP is stubbed with WebMock against this explicit base URL.
ENV["SDP_API_KEY"] ||= "test-key"
ENV["SDP_API_BASE_URL"] ||= "http://127.0.0.1:8787"
ENV["SOLANA_RPC_URL"] ||= "http://127.0.0.1:8899"

require_relative "../config/environment"
require "rails/test_help"
require_relative "test_helpers/session_test_helper"

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # Add more helper methods to be used by all tests here...
  end
end
