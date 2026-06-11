require "test_helper"
require "webmock/minitest"

module Sdp
  class FaucetTest < ActiveSupport::TestCase
    RPC_URL = "https://rpc.devnet.test"
    ADDRESS = "7g4PublicKeyBase58xyz"
    LAMPORTS = 1_000_000_000

    teardown do
      WebMock.reset!
    end

    test "success returns the airdrop signature and sends a proper JSON-RPC request" do
      stub_rpc.to_return(rpc_result("5sigAirdrop111"))

      signature = faucet.request_airdrop(ADDRESS, LAMPORTS)

      assert_equal "5sigAirdrop111", signature
      assert_requested(:post, RPC_URL) do |req|
        body = JSON.parse(req.body)
        body["jsonrpc"] == "2.0" &&
          body["method"] == "requestAirdrop" &&
          body["params"] == [ ADDRESS, LAMPORTS ] &&
          req.headers["Content-Type"] == "application/json"
      end
    end

    test "HTTP 429 raises RateLimited" do
      stub_rpc.to_return(status: 429, body: "Too Many Requests")

      assert_raises(Sdp::Faucet::RateLimited) { faucet.request_airdrop(ADDRESS, LAMPORTS) }
    end

    test "JSON-RPC error with rate-limit text raises RateLimited" do
      stub_rpc.to_return(rpc_error("airdrop request rate limit reached for the day"))

      error = assert_raises(Sdp::Faucet::RateLimited) { faucet.request_airdrop(ADDRESS, LAMPORTS) }
      assert_match(/rate limit/i, error.message)
    end

    test "JSON-RPC error without rate-limit text raises Unavailable" do
      stub_rpc.to_return(rpc_error("Invalid params: invalid pubkey"))

      error = assert_raises(Sdp::Faucet::Unavailable) { faucet.request_airdrop(ADDRESS, LAMPORTS) }
      assert_match(/invalid pubkey/i, error.message)
    end

    test "HTTP 500 raises Unavailable" do
      stub_rpc.to_return(status: 500, body: "oops")

      assert_raises(Sdp::Faucet::Unavailable) { faucet.request_airdrop(ADDRESS, LAMPORTS) }
    end

    test "2xx body without result or error raises Unavailable" do
      stub_rpc.to_return(status: 200, body: { jsonrpc: "2.0", id: 1 }.to_json)

      assert_raises(Sdp::Faucet::Unavailable) { faucet.request_airdrop(ADDRESS, LAMPORTS) }
    end

    test "read-timeout raises TimedOut after exactly one attempt — a faucet POST is never retried" do
      stub = stub_rpc.to_raise(Net::ReadTimeout)

      assert_raises(Sdp::Faucet::TimedOut) { faucet.request_airdrop(ADDRESS, LAMPORTS) }
      assert_requested(stub, times: 1)
    end

    test "connect-timeout raises Unavailable — the airdrop was never requested, fallback is safe" do
      stub = stub_rpc.to_timeout

      assert_raises(Sdp::Faucet::Unavailable) { faucet.request_airdrop(ADDRESS, LAMPORTS) }
      assert_requested(stub, times: 1)
    end

    test "connection refused raises Unavailable after exactly one attempt" do
      stub = stub_rpc.to_raise(Errno::ECONNREFUSED)

      assert_raises(Sdp::Faucet::Unavailable) { faucet.request_airdrop(ADDRESS, LAMPORTS) }
      assert_requested(stub, times: 1)
    end

    test "defaults the RPC URL from SOLANA_RPC_URL" do
      assert_equal ENV.fetch("SOLANA_RPC_URL"), Sdp::Faucet.new.rpc_url
    end

    private

    def faucet
      Sdp::Faucet.new(rpc_url: RPC_URL)
    end

    def stub_rpc
      stub_request(:post, RPC_URL)
    end

    def rpc_result(signature)
      {
        status: 200,
        headers: { "Content-Type" => "application/json" },
        body: { jsonrpc: "2.0", result: signature, id: 1 }.to_json
      }
    end

    def rpc_error(message, code: -32602)
      {
        status: 200,
        headers: { "Content-Type" => "application/json" },
        body: { jsonrpc: "2.0", error: { code: code, message: message }, id: 1 }.to_json
      }
    end
  end
end
