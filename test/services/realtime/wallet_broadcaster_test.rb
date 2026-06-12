require "test_helper"
require "webmock/minitest"
require "turbo/broadcastable/test_helper"

module Realtime
  class WalletBroadcasterTest < ActiveSupport::TestCase
    include Turbo::Broadcastable::TestHelper

    SDP_URL = ENV.fetch("SDP_API_BASE_URL")
    WALLET_ID = "wal_rt_me"
    ADDRESS = "RtPubKey111111111111111111111111"
    FRIEND_WALLET_ID = "wal_rt_friend"
    FRIEND_ADDRESS = "RtFriendKey222222222222222222222"

    setup do
      @user = create_wallet_user("Rita Realtime", "rita@example.com", WALLET_ID, ADDRESS)
      @friend = create_wallet_user("Frida Friend", "frida-rt@example.com", FRIEND_WALLET_ID, FRIEND_ADDRESS)
      WalletBroadcaster.retry_delay = 0 # failure paths retry; don't sleep in tests
    end

    teardown do
      WalletBroadcaster.retry_delay = 2
      WebMock.reset!
    end

    test "successful SDP fetch broadcasts balance, latest activity, and feed updates" do
      stub_balances([ sol_row("1.5") ])
      stub_transfer_list([
        row(direction: "inbound", status: "confirmed", signature: "5sigRt1",
            source: FRIEND_ADDRESS, destination: ADDRESS, amount: "0.5")
      ])

      streams = capture_turbo_stream_broadcasts(@user.realtime_stream) do
        WalletBroadcaster.call(ADDRESS)
      end

      # Activity first, price-dependent balance last — the money movement
      # must never wait on a slow Jupiter fetch.
      assert_equal %w[latest-activity activity balance], streams.map { |s| s["target"] }
      assert streams.all? { |s| s["action"] == "update" }

      balance_html = streams[2].to_html
      assert_includes balance_html, "1.5"
      assert_includes balance_html, "balance-visibility"

      latest_html = streams[0].to_html
      assert_includes latest_html, "Received from Frida Friend"
    end

    test "balance broadcast carries the USD line when Jupiter prices SOL" do
      stub_balances([ sol_row("1.5") ])
      stub_transfer_list([])
      stub_request(:get, "https://api.jup.ag/price/v3")
        .with(query: hash_including({}))
        .to_return(
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: { Sdp::Price::SOL_MINT => { "usdPrice" => 100.0 } }.to_json
        )

      streams = capture_turbo_stream_broadcasts(@user.realtime_stream) do
        WalletBroadcaster.call(ADDRESS)
      end

      balance_html = streams[2].to_html
      assert_includes balance_html, "≈ $150.00"
      assert_includes balance_html, "balance__usd"
    end

    test "SDP transfers failure broadcasts nothing" do
      stub_balances([ sol_row("1.5") ])
      stub_request(:get, "#{SDP_URL}/v1/payments/transfers")
        .with(query: { "wallet" => WALLET_ID })
        .to_timeout

      assert_no_turbo_stream_broadcasts(@user.realtime_stream) do
        WalletBroadcaster.call(ADDRESS)
      end
    end

    test "SDP balances failure broadcasts nothing" do
      stub_request(:get, "#{SDP_URL}/v1/payments/wallets/#{WALLET_ID}/balances")
        .to_raise(Errno::ECONNREFUSED)

      assert_no_turbo_stream_broadcasts(@user.realtime_stream) do
        WalletBroadcaster.call(ADDRESS)
      end
    end

    test "balances response without a SOL row broadcasts nothing — never an error state" do
      stub_balances([ { token: "USDC", mint: "EPj", amount: "2000000", uiAmount: "2", decimals: 6 } ])

      assert_no_turbo_stream_broadcasts(@user.realtime_stream) do
        WalletBroadcaster.call(ADDRESS)
      end
    end

    test "unknown wallet address is a silent no-op with no SDP calls" do
      WalletBroadcaster.call("UnknownAddr44444444444444444444")

      assert_not_requested :get, %r{#{Regexp.escape(SDP_URL)}/v1/payments}
    end

    test "latest broadcast is capped to the compact strip length" do
      stub_balances([ sol_row("3") ])
      rows = (1..6).map do |i|
        row(direction: "outbound", status: "confirmed", signature: "sigRt#{i}",
            source: WALLET_ID, destination: "ExternalAddr#{i}9999999999999999", amount: "0.1")
      end
      stub_transfer_list(rows)

      streams = capture_turbo_stream_broadcasts(@user.realtime_stream) do
        WalletBroadcaster.call(ADDRESS)
      end

      latest_html = streams[0].to_html
      assert_equal ActivityFeed::LATEST_COUNT, latest_html.scan(/activity__row /).size
      feed_html = streams[1].to_html
      assert_equal 6, feed_html.scan(/activity__row /).size
    end

    private

    # create_wallet_user and row come from WalletTestHelper (test_helper.rb).
    def stub_transfer_list(rows)
      super(rows, wallet_id: WALLET_ID)
    end

    def sol_row(ui_amount)
      { token: "SOL", mint: "So111", amount: "0", uiAmount: ui_amount, decimals: 9 }
    end

    def stub_balances(balances)
      stub_request(:get, "#{SDP_URL}/v1/payments/wallets/#{WALLET_ID}/balances")
        .to_return(
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: {
            data: {
              walletBalances: { walletId: WALLET_ID, address: ADDRESS, balances: balances }
            },
            meta: {}
          }.to_json
        )
    end
  end
end
