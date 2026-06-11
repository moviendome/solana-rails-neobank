require "test_helper"
require "webmock/minitest"

class ActivityControllerTest < ActionDispatch::IntegrationTest
  SDP_URL = ENV.fetch("SDP_API_BASE_URL") # http://127.0.0.1:8787 (test_helper)
  WALLET_ID = "wal_me"
  ADDRESS = "MyPubKey111111111111111111111111"
  FRIEND_WALLET_ID = "wal_friend"
  FRIEND_ADDRESS = "FriendPubKey22222222222222222222"

  setup do
    @user = create_wallet_user("Me Myself", "me@example.com", WALLET_ID, ADDRESS)
    @friend = create_wallet_user("Frida Friend", "frida@example.com", FRIEND_WALLET_ID, FRIEND_ADDRESS)
    sign_in_as @user
  end

  teardown { WebMock.reset! }

  # -- scenario 9: feed rendering per status and direction ----------------------

  test "feed renders every status and direction with the right label and state" do
    stub_transfer_list([
      # Inbound airdrop: no app user owns the source → labeled Deposit.
      row(direction: "inbound", status: "confirmed", signature: "5sigAirdrop111",
          source: "FaucetAddr99999999999999999999", destination: ADDRESS, amount: "1"),
      # Inbound from an app user → Received from <name>.
      row(direction: "inbound", status: "confirmed", signature: "5sigFromFrida222",
          source: FRIEND_ADDRESS, destination: ADDRESS, amount: "0.5"),
      # Outbound confirmed → Sent to <name> with explorer proof.
      row(direction: "outbound", status: "confirmed", signature: "5sigToFrida333",
          source: WALLET_ID, destination: FRIEND_ADDRESS, amount: "0.25"),
      # Outbound still processing → subtle pending row, no proof link.
      row(direction: "outbound", status: "processing", signature: nil,
          source: WALLET_ID, destination: FRIEND_ADDRESS, amount: "0.1"),
      # Outbound failed → muted error row.
      row(direction: "outbound", status: "failed", signature: nil,
          source: WALLET_ID, destination: FRIEND_ADDRESS, amount: "0.2")
    ])

    get activity_path

    assert_response :success

    # Labels
    assert_match "Deposit", response.body
    assert_match "Received from Frida Friend", response.body
    assert_match "Sent to Frida Friend", response.body

    # Proof links only for landed rows, always with the devnet cluster param.
    assert_match "https://explorer.solana.com/tx/5sigAirdrop111?cluster=devnet", response.body
    assert_match "https://explorer.solana.com/tx/5sigFromFrida222?cluster=devnet", response.body
    assert_match "https://explorer.solana.com/tx/5sigToFrida333?cluster=devnet", response.body

    # States
    assert_match "activity__row--processing", response.body
    assert_match "Pending…", response.body
    assert_match "activity__row--failed", response.body
    assert_match "Failed — no money moved", response.body

    # Signs
    assert_match "+1 SOL", response.body
    assert_match "−0.25 SOL", response.body
  end

  test "inbound row from an unknown source is labeled Deposit, not Received" do
    stub_transfer_list([
      row(direction: "inbound", status: "finalized", signature: "5sigOutside444",
          source: "SomeExternalWallet7777777777777", destination: ADDRESS, amount: "3")
    ])

    get activity_path

    assert_response :success
    assert_match "Deposit", response.body
    assert_no_match(/Received from/, response.body)
  end

  test "feed subscribes to the wallet stream instead of polling" do
    stub_transfer_list([])

    get activity_path

    assert_response :success
    assert_match "turbo-cable-stream-source", response.body
    assert_no_match(/data-controller="poll"/, response.body)
    assert_match(/<turbo-frame[^>]+id="activity"/, response.body)
  end

  test "empty feed shows the getting-started state" do
    stub_transfer_list([])

    get activity_path

    assert_response :success
    assert_match "No activity yet", response.body
  end

  test "SDP being unreachable renders the honest unavailable state" do
    stub_request(:get, "#{SDP_URL}/v1/payments/transfers")
      .with(query: { "wallet" => WALLET_ID })
      .to_timeout

    get activity_path

    assert_response :success
    assert_match "Activity is unavailable right now", response.body
  end

  test "user without a ready wallet is sent home" do
    @user.update!(sdp_wallet_id: nil, wallet_address: nil)

    get activity_path

    assert_redirected_to root_path
  end

  # -- scenario 10 (U6): recurring executions are labeled in the feed ------------

  test "an outbound row whose signature matches a recurring execution is labeled Recurring" do
    schedule = RecurringPayment.create!(
      user: @user, recipient: @friend, amount: "0.25", interval_seconds: 3600
    )
    schedule.executions.create!(
      period_index: 1, status: "confirmed", signature: "5sigRecurFeed555", executed_at: Time.current
    )

    stub_transfer_list([
      # Fired by the schedule → Recurring label.
      row(direction: "outbound", status: "confirmed", signature: "5sigRecurFeed555",
          source: WALLET_ID, destination: FRIEND_ADDRESS, amount: "0.25"),
      # Ordinary manual send → unchanged label.
      row(direction: "outbound", status: "confirmed", signature: "5sigManual666",
          source: WALLET_ID, destination: FRIEND_ADDRESS, amount: "0.1")
    ])

    get activity_path

    assert_response :success
    assert_match "Recurring · Frida Friend", response.body
    assert_match "Sent to Frida Friend", response.body
    assert_match "https://explorer.solana.com/tx/5sigRecurFeed555?cluster=devnet", response.body
  end

  test "another user's recurring execution signature does not relabel my row" do
    other = create_wallet_user("Otto Other", "otto@example.com", "wal_otto", "OttoAddr77777777777777777777777")
    schedule = RecurringPayment.create!(
      user: other, recipient: @friend, amount: "0.25", interval_seconds: 3600
    )
    schedule.executions.create!(
      period_index: 1, status: "confirmed", signature: "5sigNotMine777", executed_at: Time.current
    )

    stub_transfer_list([
      row(direction: "outbound", status: "confirmed", signature: "5sigNotMine777",
          source: WALLET_ID, destination: FRIEND_ADDRESS, amount: "0.25")
    ])

    get activity_path

    assert_response :success
    assert_no_match(/Recurring ·/, response.body)
    assert_match "Sent to Frida Friend", response.body
  end

  test "latest renders at most four entries inside its frame with a See all link" do
    rows = (1..6).map do |i|
      { id: "tr_#{i}", direction: "outbound", status: "confirmed", amount: "0.1",
        token: "SOL", source: WALLET_ID, destination: "ExternalAddr#{i}",
        signature: "sig#{i}", createdAt: "2026-06-11T0#{i}:00:00Z" }
    end
    stub_transfer_list(rows)

    get latest_activity_path

    assert_response :success
    assert_match %r{<turbo-frame id="latest-activity">}, response.body
    assert_equal 4, response.body.scan(/activity__row /).size
    assert_match "See all", response.body
  end

  test "latest renders the honest unavailable state when SDP is down" do
    stub_request(:get, %r{/v1/payments/transfers}).to_raise(Errno::ECONNREFUSED)

    get latest_activity_path

    assert_response :success
    assert_match "Activity is unavailable", response.body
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
