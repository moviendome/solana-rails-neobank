ENV["RAILS_ENV"] ||= "test"

# Tests never hit a real SDP stack: Solrengine::Sdp.client is built from
# these and all HTTP is stubbed with WebMock against this explicit base URL.
ENV["SDP_API_KEY"] ||= "test-key"
ENV["SDP_API_BASE_URL"] ||= "http://127.0.0.1:8787"
ENV["SOLANA_RPC_URL"] ||= "http://127.0.0.1:8899"

require_relative "../config/environment"
require "rails/test_help"
require "webmock/minitest"
require_relative "test_helpers/session_test_helper"
require_relative "test_helpers/wallet_test_helper"

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    include WalletTestHelper

    # Default Jupiter price stub: "no price available", so the USD line is
    # simply absent wherever a test renders the balance without caring about
    # pricing. Tests that do care register their own stub, which WebMock
    # prefers (last registered wins). Registered per-test because teardowns
    # call WebMock.reset!.
    setup do
      stub_request(:get, "https://api.jup.ag/price/v3")
        .with(query: hash_including({}))
        .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: "{}")
    end
  end
end
