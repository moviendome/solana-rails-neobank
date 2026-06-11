# frozen_string_literal: true

require "test_helper"
require "webmock/minitest"

module Sdp
  class ClientTest < ActiveSupport::TestCase
    BASE_URL = "http://sdp.test:8787"

    setup do
      @client = Sdp::Client.new(base_url: BASE_URL, api_key: "test-key")
    end

    teardown do
      WebMock.reset!
    end

    # -- construction guard ---------------------------------------------------

    test "raises ConfigurationError when api_key is nil" do
      error = assert_raises(Sdp::ConfigurationError) do
        Sdp::Client.new(base_url: BASE_URL, api_key: nil)
      end
      assert_match(/SDP_API_KEY/, error.message)
    end

    test "raises ConfigurationError when api_key is blank" do
      assert_raises(Sdp::ConfigurationError) do
        Sdp::Client.new(base_url: BASE_URL, api_key: "   ")
      end
    end

    # -- happy paths ----------------------------------------------------------

    test "create_wallet includes provider in the body when given" do
    stub = stub_request(:post, "#{BASE_URL}/v1/wallets")
      .with(body: { label: "user-9", provider: "privy" }.to_json)
      .to_return(status: 201, headers: { "Content-Type" => "application/json" },
                 body: { data: { wallet: { walletId: "w9", publicKey: "PK9" } }, meta: {} }.to_json)

    wallet = @client.create_wallet(label: "user-9", provider: "privy")
    assert_equal "w9", wallet.id
    assert_requested(stub)
  end

  test "create_wallet posts to /v1/wallets and returns wallet id and public key" do
      stub = stub_request(:post, "#{BASE_URL}/v1/wallets")
        .with(headers: { "Authorization" => "Bearer test-key", "Content-Type" => "application/json" })
        .to_return(
          status: 201,
          headers: { "Content-Type" => "application/json" },
          body: {
            data: {
              wallet: {
                id: "row-1",
                walletId: "wal_123",
                publicKey: "7g4PublicKeyBase58",
                label: "demo",
                status: "active",
                createdAt: "2026-06-10T12:00:00Z"
              }
            },
            meta: { requestId: "req-1" }
          }.to_json
        )

      wallet = @client.create_wallet(label: "demo")

      assert_requested(stub)
      assert_equal "wal_123", wallet.id
      assert_equal "7g4PublicKeyBase58", wallet.public_key
      assert_equal "demo", wallet.label
    end

    test "create_wallet sends the label in the request body" do
      stub = stub_request(:post, "#{BASE_URL}/v1/wallets")
        .with(body: { label: "treasury" }.to_json)
        .to_return(status: 201, body: wallet_body("wal_t"), headers: json_headers)

      @client.create_wallet(label: "treasury")
      assert_requested(stub)
    end

    test "list_wallets gets /v1/wallets and maps walletId to Wallet#id" do
      stub = stub_request(:get, "#{BASE_URL}/v1/wallets")
        .with(headers: { "Authorization" => "Bearer test-key" })
        .to_return(
          status: 200,
          headers: json_headers,
          body: {
            data: {
              wallets: [
                { id: "row-1", walletId: "wal_123", publicKey: "PubKeyA", label: "user-1", status: "active" },
                { id: "row-2", walletId: "wal_456", publicKey: "PubKeyB", label: "treasury", status: "active" }
              ]
            },
            meta: { total: 2 }
          }.to_json
        )

      wallets = @client.list_wallets

      assert_requested(stub)
      assert_equal 2, wallets.size
      assert_equal "wal_123", wallets.first.id
      assert_equal "PubKeyA", wallets.first.public_key
      assert_equal "user-1", wallets.first.label
      assert_equal "wal_456", wallets.last.id
    end

    test "list_wallets handles a bare array envelope and an empty list" do
      stub_request(:get, "#{BASE_URL}/v1/wallets")
        .to_return(
          status: 200,
          headers: json_headers,
          body: { data: [ { walletId: "wal_789", publicKey: "PubKeyC", label: "x", status: "active" } ],
                  meta: {} }.to_json
        )

      wallets = @client.list_wallets
      assert_equal [ "wal_789" ], wallets.map(&:id)

      WebMock.reset!
      stub_request(:get, "#{BASE_URL}/v1/wallets")
        .to_return(status: 200, headers: json_headers, body: { data: { wallets: [] }, meta: {} }.to_json)

      assert_equal [], @client.list_wallets
    end

    test "list_wallets maps errors like every other endpoint" do
      stub_request(:get, "#{BASE_URL}/v1/wallets")
        .to_return(status: 401, headers: json_headers, body: error_body("UNAUTHORIZED", "Invalid API key"))

      error = assert_raises(Sdp::Unauthorized) { @client.list_wallets }
      assert_equal "Invalid API key", error.message
      assert_equal 401, error.http_status
    end

    test "list_wallets is a GET — it retries once on read-timeout then raises Sdp::Timeout" do
      stub = stub_request(:get, "#{BASE_URL}/v1/wallets").to_raise(Net::ReadTimeout)

      assert_raises(Sdp::Timeout) { @client.list_wallets }
      assert_requested(stub, times: 2)
    end

    test "balances returns the balances array with snake_case symbol keys" do
      stub_request(:get, "#{BASE_URL}/v1/payments/wallets/wal_123/balances")
        .with(headers: { "Authorization" => "Bearer test-key" })
        .to_return(
          status: 200,
          headers: json_headers,
          body: {
            data: {
              walletBalances: {
                walletId: "wal_123",
                address: "7g4PublicKeyBase58",
                balances: [
                  { token: "SOL", mint: "So111...", amount: "1500000000", uiAmount: "1.5", decimals: 9 },
                  { token: "USDC", mint: "EPj...", amount: "2000000", uiAmount: "2", decimals: 6 }
                ]
              }
            },
            meta: {}
          }.to_json
        )

      balances = @client.balances("wal_123")

      assert_equal 2, balances.size
      sol = balances.first
      assert_equal "SOL", sol[:token]
      assert_equal "1.5", sol[:ui_amount]
      assert_equal 9, sol[:decimals]
    end

    test "balances returns what SDP sent even when the SOL entry is missing" do
      stub_request(:get, "#{BASE_URL}/v1/payments/wallets/wal_123/balances")
        .to_return(
          status: 200,
          headers: json_headers,
          body: {
            data: { walletBalances: { walletId: "wal_123", address: "x", balances: [] } },
            meta: {}
          }.to_json
        )

      balances = @client.balances("wal_123")

      assert_equal [], balances
      assert_nil balances.find { |b| b[:token] == "SOL" } # caller decides "unavailable", not 0
    end

    test "create_transfer posts SOL transfer with string amount and returns transfer with signature" do
      stub = stub_request(:post, "#{BASE_URL}/v1/payments/transfers")
        .with(
          headers: { "Authorization" => "Bearer test-key" },
          body: { source: "wal_a", destination: "wal_b", token: "SOL", amount: "0.25", memo: "rent" }.to_json
        )
        .to_return(
          status: 200,
          headers: json_headers,
          body: {
            data: {
              transfer: {
                id: "tr_1",
                direction: "outbound",
                status: "confirmed",
                signature: "5sigBase58",
                token: "SOL",
                amount: "0.25",
                source: "wal_a",
                destination: "wal_b",
                memo: "rent",
                createdAt: "2026-06-10T12:00:00Z"
              }
            },
            meta: {}
          }.to_json
        )

      transfer = @client.create_transfer(source: "wal_a", destination: "wal_b", amount: 0.25, memo: "rent")

      assert_requested(stub)
      assert_equal "tr_1", transfer.id
      assert_equal "confirmed", transfer.status
      assert_equal "5sigBase58", transfer.signature
      assert_equal "0.25", transfer.amount
    end

    test "create_transfer omits memo when not given" do
      stub = stub_request(:post, "#{BASE_URL}/v1/payments/transfers")
        .with(body: { source: "wal_a", destination: "wal_b", token: "SOL", amount: "1" }.to_json)
        .to_return(status: 200, headers: json_headers, body: transfer_body("tr_2"))

      @client.create_transfer(source: "wal_a", destination: "wal_b", amount: "1")
      assert_requested(stub)
    end

    test "list_transfers gets transfers for a wallet and returns array of hashes" do
      stub_request(:get, "#{BASE_URL}/v1/payments/transfers?wallet=wal_123")
        .with(headers: { "Authorization" => "Bearer test-key" })
        .to_return(
          status: 200,
          headers: json_headers,
          body: {
            data: [
              {
                id: "tr_1", direction: "outbound", status: "confirmed", signature: "sigA",
                token: "SOL", amount: "0.25", source: "wal_123", destination: "wal_b",
                memo: "rent", createdAt: "2026-06-10T12:00:00Z"
              },
              {
                id: "tr_0", direction: "inbound", status: "confirmed", signature: "sigB",
                token: "SOL", amount: "1", destination: "wal_123",
                createdAt: "2026-06-10T11:00:00Z"
              }
            ],
            meta: { total: 2, page: 1, pageSize: 20 }
          }.to_json
        )

      transfers = @client.list_transfers(wallet: "wal_123")

      assert_equal 2, transfers.size
      first = transfers.first
      assert_equal "tr_1", first[:id]
      assert_equal "outbound", first[:direction]
      assert_equal "confirmed", first[:status]
      assert_equal "sigA", first[:signature]
      assert_equal "0.25", first[:amount]
      assert_equal "wal_123", first[:source]
      assert_equal "wal_b", first[:destination]
      assert_equal "rent", first[:memo]
      assert_equal "2026-06-10T12:00:00Z", first[:created_at]
      assert_equal "inbound", transfers.last[:direction]
    end

    test "list_transfers passes extra filters as query params" do
      stub = stub_request(:get, "#{BASE_URL}/v1/payments/transfers")
        .with(query: { "wallet" => "wal_123", "status" => "processing" })
        .to_return(status: 200, headers: json_headers, body: { data: [], meta: {} }.to_json)

      assert_equal [], @client.list_transfers(wallet: "wal_123", status: "processing")
      assert_requested(stub)
    end

    # -- error mapping --------------------------------------------------------

    test "401 UNAUTHORIZED raises Sdp::Unauthorized with the SDP message" do
      stub_request(:get, balances_url)
        .to_return(status: 401, headers: json_headers, body: error_body("UNAUTHORIZED", "Invalid API key"))

      error = assert_raises(Sdp::Unauthorized) { @client.balances("wal_123") }
      assert_equal "Invalid API key", error.message
      assert_equal "UNAUTHORIZED", error.code
      assert_equal 401, error.http_status
    end

    test "403 INSUFFICIENT_PERMISSIONS raises Sdp::InsufficientPermissions" do
      stub_request(:post, "#{BASE_URL}/v1/wallets")
        .to_return(
          status: 403,
          headers: json_headers,
          body: error_body("INSUFFICIENT_PERMISSIONS", "Key lacks custody:admin scope")
        )

      error = assert_raises(Sdp::InsufficientPermissions) { @client.create_wallet }
      assert_equal "Key lacks custody:admin scope", error.message
    end

    test "403 FORBIDDEN raises Sdp::Forbidden (not InsufficientPermissions)" do
      stub_request(:get, balances_url)
        .to_return(status: 403, headers: json_headers, body: error_body("FORBIDDEN", "Wallet not in project"))

      error = assert_raises(Sdp::Forbidden) { @client.balances("wal_123") }
      refute_instance_of Sdp::InsufficientPermissions, error
      assert_equal "Wallet not in project", error.message
    end

    test "429 RATE_LIMITED raises Sdp::RateLimited" do
      stub_request(:get, balances_url)
        .to_return(status: 429, headers: json_headers, body: error_body("RATE_LIMITED", "Too many requests"))

      error = assert_raises(Sdp::RateLimited) { @client.balances("wal_123") }
      assert_equal "Too many requests", error.message
    end

    test "404 NOT_FOUND raises Sdp::NotFound" do
      stub_request(:get, balances_url)
        .to_return(status: 404, headers: json_headers, body: error_body("NOT_FOUND", "Wallet not found"))

      error = assert_raises(Sdp::NotFound) { @client.balances("wal_123") }
      assert_equal "Wallet not found", error.message
    end

    test "400 BAD_REQUEST raises Sdp::BadRequest" do
      stub_request(:post, "#{BASE_URL}/v1/payments/transfers")
        .to_return(status: 400, headers: json_headers, body: error_body("BAD_REQUEST", "amount must be positive"))

      error = assert_raises(Sdp::BadRequest) do
        @client.create_transfer(source: "a", destination: "b", amount: "-1")
      end
      assert_equal "amount must be positive", error.message
    end

    test "500 without SDP error shape raises Sdp::Unavailable on POST without retry" do
      stub = stub_request(:post, "#{BASE_URL}/v1/payments/transfers")
        .to_return(status: 500, body: "<html>Internal Server Error</html>")

      error = assert_raises(Sdp::Unavailable) do
        @client.create_transfer(source: "a", destination: "b", amount: "1")
      end
      assert_equal 500, error.http_status
      assert_requested(stub, times: 1)
    end

    test "connection refused raises Sdp::Unavailable" do
      stub_request(:post, "#{BASE_URL}/v1/wallets").to_raise(Errno::ECONNREFUSED)

      assert_raises(Sdp::Unavailable) { @client.create_wallet }
    end

    test "TRANSACTION_FAILED raises Sdp::TransactionFailed specifically" do
      stub_request(:post, "#{BASE_URL}/v1/payments/transfers")
        .to_return(
          status: 400,
          headers: json_headers,
          body: error_body("TRANSACTION_FAILED", "Transaction simulation failed: insufficient lamports")
        )

      error = assert_raises(Sdp::TransactionFailed) do
        @client.create_transfer(source: "a", destination: "b", amount: "999")
      end
      assert_equal "Transaction simulation failed: insufficient lamports", error.message
      assert_equal "TRANSACTION_FAILED", error.code
    end

    test "TRANSACTION_FAILED on a 500 still raises Sdp::TransactionFailed, not Unavailable" do
      stub_request(:post, "#{BASE_URL}/v1/payments/transfers")
        .to_return(status: 500, headers: json_headers, body: error_body("TRANSACTION_FAILED", "send failed"))

      error = assert_raises(Sdp::TransactionFailed) do
        @client.create_transfer(source: "a", destination: "b", amount: "1")
      end
      assert_equal "send failed", error.message
    end

    # -- retry policy ---------------------------------------------------------

    test "GET read-timeout retries once then raises Sdp::Timeout (exactly 2 attempts)" do
      stub = stub_request(:get, balances_url).to_raise(Net::ReadTimeout)

      assert_raises(Sdp::Timeout) { @client.balances("wal_123") }
      assert_requested(stub, times: 2)
    end

    test "connect-timeout raises Sdp::Unavailable — the request was never sent" do
      # WebMock's to_timeout raises Net::OpenTimeout: connection never opened.
      stub = stub_request(:get, balances_url).to_timeout

      assert_raises(Sdp::Unavailable) { @client.balances("wal_123") }
      assert_requested(stub, times: 2) # GETs retry Unavailable once too
    end

    test "GET succeeds on the retry after a single timeout" do
      stub = stub_request(:get, balances_url)
        .to_timeout
        .then
        .to_return(
          status: 200,
          headers: json_headers,
          body: { data: { walletBalances: { balances: [ { token: "SOL", uiAmount: "1" } ] } }, meta: {} }.to_json
        )

      balances = @client.balances("wal_123")

      assert_equal "1", balances.first[:ui_amount]
      assert_requested(stub, times: 2)
    end

    test "GET retries once on Unavailable (5xx) then raises" do
      stub = stub_request(:get, balances_url).to_return(status: 502, body: "Bad Gateway")

      assert_raises(Sdp::Unavailable) { @client.balances("wal_123") }
      assert_requested(stub, times: 2)
    end

    test "POST transfer read-timeout raises Sdp::Timeout immediately with exactly 1 attempt" do
      stub = stub_request(:post, "#{BASE_URL}/v1/payments/transfers").to_raise(Net::ReadTimeout)

      assert_raises(Sdp::Timeout) do
        @client.create_transfer(source: "wal_a", destination: "wal_b", amount: "1")
      end
      assert_requested(stub, times: 1)
    end

    test "POST transfer connect-timeout raises Sdp::Unavailable with exactly 1 attempt — never sent, never retried" do
      stub = stub_request(:post, "#{BASE_URL}/v1/payments/transfers").to_timeout

      assert_raises(Sdp::Unavailable) do
        @client.create_transfer(source: "wal_a", destination: "wal_b", amount: "1")
      end
      assert_requested(stub, times: 1)
    end

    test "POST wallet creation never retries on read-timeout either" do
      stub = stub_request(:post, "#{BASE_URL}/v1/wallets").to_raise(Net::ReadTimeout)

      assert_raises(Sdp::Timeout) { @client.create_wallet }
      assert_requested(stub, times: 1)
    end

    private

    def balances_url
      "#{BASE_URL}/v1/payments/wallets/wal_123/balances"
    end

    def json_headers
      { "Content-Type" => "application/json" }
    end

    def error_body(code, message)
      { error: { code: code, message: message }, meta: { requestId: "req-err" } }.to_json
    end

    def wallet_body(wallet_id)
      {
        data: { wallet: { id: "row", walletId: wallet_id, publicKey: "pk", status: "active" } },
        meta: {}
      }.to_json
    end

    def transfer_body(id)
      {
        data: {
          transfer: {
            id: id, direction: "outbound", status: "confirmed", signature: "sig",
            token: "SOL", amount: "1", source: "wal_a", destination: "wal_b",
            createdAt: "2026-06-10T12:00:00Z"
          }
        },
        meta: {}
      }.to_json
    end
  end
end
