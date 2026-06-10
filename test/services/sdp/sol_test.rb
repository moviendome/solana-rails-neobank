# frozen_string_literal: true

require "test_helper"
require "webmock/minitest"

module Sdp
  class SolTest < ActiveSupport::TestCase
    BASE_URL = ENV.fetch("SDP_API_BASE_URL") # test_helper pins this
    WALLET_ID = "wal_sol_test"

    teardown do
      WebMock.reset!
    end

    # -- fee_buffer -----------------------------------------------------------

    test "fee_buffer is ~5000 lamports as a BigDecimal" do
      assert_equal BigDecimal("0.000005"), Sdp::Sol.fee_buffer
      assert_kind_of BigDecimal, Sdp::Sol.fee_buffer
      assert_equal Sdp::Sol::FEE_BUFFER, Sdp::Sol.fee_buffer
    end

    # -- read_balance ---------------------------------------------------------

    test "read_balance returns the SOL ui_amount as a BigDecimal" do
      stub_balances([ { token: "SOL", mint: "So111", amount: "1500000000", uiAmount: "1.5", decimals: 9 } ])

      balance = Sdp::Sol.read_balance(WALLET_ID)

      assert_equal BigDecimal("1.5"), balance
      assert_kind_of BigDecimal, balance
    end

    test "read_balance returns nil when the SOL row is missing — never 0" do
      stub_balances([ { token: "USDC", mint: "EPjF...", amount: "0", uiAmount: "0", decimals: 6 } ])

      assert_nil Sdp::Sol.read_balance(WALLET_ID)
    end

    test "read_balance returns nil when the balances list is empty" do
      stub_balances([])

      assert_nil Sdp::Sol.read_balance(WALLET_ID)
    end

    test "read_balance returns nil when SDP errors" do
      stub_request(:get, "#{BASE_URL}/v1/payments/wallets/#{WALLET_ID}/balances")
        .to_return(status: 500, body: { error: { code: "INTERNAL", message: "boom" } }.to_json)

      assert_nil Sdp::Sol.read_balance(WALLET_ID)
    end

    test "read_balance returns nil when SDP is unreachable" do
      stub_request(:get, "#{BASE_URL}/v1/payments/wallets/#{WALLET_ID}/balances")
        .to_raise(Errno::ECONNREFUSED)

      assert_nil Sdp::Sol.read_balance(WALLET_ID)
    end

    test "read_balance returns nil when the SOL row carries no usable amount" do
      stub_balances([ { token: "SOL", mint: "So111", amount: "0", uiAmount: nil, decimals: 9 } ])

      assert_nil Sdp::Sol.read_balance(WALLET_ID)
    end

    # -- format ---------------------------------------------------------------

    test "format renders plain decimal strings and passes nil through" do
      assert_equal "1.5", Sdp::Sol.format(BigDecimal("1.5"))
      assert_equal "0.000005", Sdp::Sol.format(BigDecimal("0.000005"))
      assert_nil Sdp::Sol.format(nil)
    end

    private

    def stub_balances(balances)
      stub_request(:get, "#{BASE_URL}/v1/payments/wallets/#{WALLET_ID}/balances")
        .to_return(
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: { data: { walletBalances: { walletId: WALLET_ID, balances: balances } } }.to_json
        )
    end
  end
end
