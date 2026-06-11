require "test_helper"
require "webmock/minitest"

class ActivityFeedTest < ActiveSupport::TestCase
  SDP_URL = ENV.fetch("SDP_API_BASE_URL")
  WALLET_ID = "wal_feed_me"
  ADDRESS = "FeedPubKey1111111111111111111111"
  FRIEND_WALLET_ID = "wal_feed_friend"
  FRIEND_ADDRESS = "FeedFriendKey2222222222222222222"

  setup do
    @user = create_wallet_user("Mia Model", "mia@example.com", WALLET_ID, ADDRESS)
    @friend = create_wallet_user("Frida Friend", "frida-feed@example.com", FRIEND_WALLET_ID, FRIEND_ADDRESS)
  end

  teardown { WebMock.reset! }

  test "labels inbound from an app user as Received, unknown source as Deposit" do
    stub_transfer_list([
      row(direction: "inbound", status: "confirmed", signature: "5sigF1",
          source: FRIEND_ADDRESS, destination: ADDRESS, amount: "0.5"),
      row(direction: "inbound", status: "confirmed", signature: "5sigF2",
          source: "OutsideAddr99999999999999999999", destination: ADDRESS, amount: "1")
    ])

    labels = ActivityFeed.entries_for(@user).map(&:label)

    assert_equal [ "Received from Frida Friend", "Deposit" ], labels
  end

  test "labels my recurring execution Recurring, but not another user's" do
    schedule = RecurringPayment.create!(
      user: @user, recipient: @friend, amount: "0.25", interval_seconds: 3600
    )
    schedule.executions.create!(
      period_index: 1, status: "confirmed", signature: "5sigMine", executed_at: Time.current
    )

    other = create_wallet_user("Otto Other", "otto-feed@example.com", "wal_feed_otto", "FeedOttoKey33333333333333333333")
    other_schedule = RecurringPayment.create!(
      user: other, recipient: @friend, amount: "0.25", interval_seconds: 3600
    )
    other_schedule.executions.create!(
      period_index: 1, status: "confirmed", signature: "5sigTheirs", executed_at: Time.current
    )

    stub_transfer_list([
      row(direction: "outbound", status: "confirmed", signature: "5sigMine",
          source: WALLET_ID, destination: FRIEND_ADDRESS, amount: "0.25"),
      row(direction: "outbound", status: "confirmed", signature: "5sigTheirs",
          source: WALLET_ID, destination: FRIEND_ADDRESS, amount: "0.25")
    ])

    labels = ActivityFeed.entries_for(@user).map(&:label)

    assert_equal [ "Recurring · Frida Friend", "Sent to Frida Friend" ], labels
  end

  test "limit caps the entries returned" do
    rows = (1..6).map do |i|
      row(direction: "outbound", status: "confirmed", signature: "sig#{i}",
          source: WALLET_ID, destination: "ExternalAddr#{i}9999999999999999", amount: "0.1")
    end
    stub_transfer_list(rows)

    assert_equal 4, ActivityFeed.entries_for(@user, limit: 4).size
  end

  test "raises Sdp::Error when SDP is unreachable — callers decide the failure shape" do
    stub_request(:get, "#{SDP_URL}/v1/payments/transfers")
      .with(query: { "wallet" => WALLET_ID })
      .to_timeout

    assert_raises(Sdp::Error) { ActivityFeed.entries_for(@user) }
  end

  private

  def create_wallet_user(name, email, wallet_id, address)
    user = User.create!(name: name, email_address: email, password: "secret123")
    user.update!(sdp_wallet_id: wallet_id, wallet_address: address)
    user
  end

  def stub_transfer_list(rows)
    stub_request(:get, "#{SDP_URL}/v1/payments/transfers")
      .with(query: { "wallet" => WALLET_ID })
      .to_return(
        status: 200,
        headers: { "Content-Type" => "application/json" },
        body: { data: { transfers: rows }, meta: {} }.to_json
      )
  end

  def row(direction:, status:, signature:, source:, destination:, amount:)
    {
      id: "tr_#{signature || rand(1000)}", direction: direction, status: status,
      signature: signature, token: "SOL", amount: amount,
      source: source, destination: destination, createdAt: Time.current.iso8601
    }
  end
end
