require "test_helper"
require "webmock/minitest"

class TransfersControllerTest < ActionDispatch::IntegrationTest
  SDP_URL = ENV.fetch("SDP_API_BASE_URL") # http://127.0.0.1:8787 (test_helper)
  WALLET_ID = "wal_sender"
  ADDRESS = "SenderPubKey1111111111111111111111"
  RECIPIENT_WALLET_ID = "wal_recipient"
  RECIPIENT_ADDRESS = "RecipientPubKey22222222222222222222"

  setup do
    @user = create_wallet_user("Sender", "sender@example.com", WALLET_ID, ADDRESS)
    @recipient = create_wallet_user("Rita Recipient", "rita@example.com", RECIPIENT_WALLET_ID, RECIPIENT_ADDRESS)
    sign_in_as @user
  end

  teardown { WebMock.reset! }

  # -- scenario 1: happy path -------------------------------------------------

  test "happy path renders confirmation with an explorer link carrying the signature and cluster param" do
    stub_balance("5")
    stub_transfer_success(signature: "5sigHappyPath111")

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_redirected_to receipt_transfers_path
    follow_redirect!
    assert_response :success
    assert_no_match(/recipient_id/, response.body) # flash hash must not leak as a banner
    assert_match "Money sent", response.body
    assert_match "Rita Recipient", response.body
    assert_match "https://explorer.solana.com/tx/5sigHappyPath111?cluster=devnet", response.body
    assert_requested(:post, "#{SDP_URL}/v1/payments/transfers") do |req|
      body = JSON.parse(req.body)
      body["source"] == WALLET_ID && body["destination"] == RECIPIENT_ADDRESS &&
        body["amount"] == "1.0" && body["token"] == "SOL"
    end
  end

  # -- scenario 2: insufficient balance incl. fee buffer -----------------------

  test "amount plus fee buffer over balance shows an inline error without calling the transfer endpoint" do
    stub_balance("1")

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" } # 1 + buffer > 1

    assert_response :unprocessable_entity
    assert_match "Not enough SOL", response.body
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
  end

  test "exact balance minus fee buffer passes the pre-flight" do
    stub_balance("1")
    stub_transfer_success

    post transfers_path, params: { recipient_id: @recipient.id, amount: "0.999995" }

    assert_redirected_to receipt_transfers_path
    follow_redirect!
    assert_response :success
    assert_match "Money sent", response.body
  end

  # -- scenario 3: send max ----------------------------------------------------

  test "send max prefills amount as balance minus the fee buffer" do
    stub_balance("2")

    get new_transfer_path(max: 1)

    assert_response :success
    assert_match 'value="1.999995"', response.body
  end

  # -- scenario 4: self-transfer ------------------------------------------------

  test "forged self-transfer is rejected server-side with no SDP call" do
    post transfers_path, params: { recipient_id: @user.id, amount: "1" }

    assert_redirected_to new_transfer_path
    assert_match(/can't send money to yourself/i, flash[:alert])
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
    assert_not_requested :get, "#{SDP_URL}/v1/payments/wallets/#{WALLET_ID}/balances"
  end

  # -- scenario 5: wallet-less recipient ----------------------------------------

  test "users without a provisioned wallet never appear in the picker" do
    User.create!(name: "Wally NoWallet", email_address: "wally@example.com", password: "secret123")
    stub_balance("2")

    get new_transfer_path

    assert_response :success
    assert_match "Rita Recipient", response.body
    assert_no_match(/Wally NoWallet/, response.body)
  end

  test "the sender is excluded from the picker" do
    stub_balance("2")

    get new_transfer_path

    assert_response :success
    assert_no_match(/>Sender</, response.body)
  end

  test "forged POST to a wallet-less recipient is rejected with no SDP call" do
    walletless = User.create!(name: "Wally NoWallet", email_address: "wally@example.com", password: "secret123")

    post transfers_path, params: { recipient_id: walletless.id, amount: "1" }

    assert_redirected_to new_transfer_path
    assert_match(/wallet isn't ready/i, flash[:alert])
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
    assert_not_requested :get, "#{SDP_URL}/v1/payments/wallets/#{WALLET_ID}/balances"
  end

  # -- scenario 6: double-submit / in-flight lock --------------------------------

  test "a second submit while a transfer is in flight is rejected with zero SDP calls" do
    @user.update!(transfer_in_flight_at: Time.current) # lock held by the first request

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_redirected_to new_transfer_path
    assert_match(/transfer is already in progress/i, flash[:alert])
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
    assert_not_requested :get, "#{SDP_URL}/v1/payments/wallets/#{WALLET_ID}/balances"
  end

  test "a stale abandoned lock does not block sends forever" do
    @user.update!(transfer_in_flight_at: 10.minutes.ago)
    stub_balance("5")
    stub_transfer_success

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_redirected_to receipt_transfers_path
    follow_redirect!
    assert_response :success
    assert_match "Money sent", response.body
  end

  # -- scenario 7: timeout → reconcile (memo-based) --------------------------------
  #
  # Every manual send carries a unique memo; reconcile matches ONLY that memo.
  # Read-timeout (request sent, no response) is the unknown-outcome path —
  # connect-timeout is not (see the unreachable test below).

  test "timeout with our memo on a processing row shows pending copy and never re-creates" do
    stub_balance("5")
    stub_transfer_read_timeout
    stub_transfer_list_echoing_memo(status: "processing", signature: nil)

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_redirected_to receipt_transfers_path
    follow_redirect!
    assert_response :success
    assert_match "We can't confirm yet", response.body
    assert_match "still processing", response.body
    assert_match "Don't send it again", response.body
    assert_no_match(/safe to try again/i, response.body)
    assert_requested :post, "#{SDP_URL}/v1/payments/transfers", times: 1
  end

  test "timeout with our memo on a confirmed row shows success with the explorer link" do
    stub_balance("5")
    stub_transfer_read_timeout
    stub_transfer_list_echoing_memo(status: "confirmed", signature: "5sigReconciled222")

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_redirected_to receipt_transfers_path
    follow_redirect!
    assert_response :success
    assert_match "Money sent", response.body
    assert_match "https://explorer.solana.com/tx/5sigReconciled222?cluster=devnet", response.body
    assert_requested :post, "#{SDP_URL}/v1/payments/transfers", times: 1
  end

  test "timeout with no matching row allows a retry with a warning" do
    stub_balance("5")
    stub_transfer_read_timeout
    stub_transfer_list([]) # nothing landed

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_redirected_to receipt_transfers_path
    follow_redirect!
    assert_response :success
    assert_match "We can't confirm yet", response.body
    assert_match "safe to try again", response.body
    assert_match "Try again", response.body
    assert_requested :post, "#{SDP_URL}/v1/payments/transfers", times: 1
  end

  test "timeout reconcile never claims a memo-less row — even an identical concurrent recurring transfer" do
    # The dangerous shape: a recurring schedule to the SAME recipient for the
    # SAME amount fires while our manual send times out. Its row has no (or a
    # different) memo, so it must never be claimed as this send — claiming it
    # would mask a double payment behind a confident receipt.
    schedule = RecurringPayment.create!(
      user: @user, recipient: @recipient, amount: "1", interval_seconds: 3600
    )
    schedule.executions.create!(
      period_index: 0, status: "pending", executed_at: nil
    )

    stub_balance("5")
    stub_transfer_read_timeout
    stub_transfer_list([
      outbound_row(status: "confirmed", signature: "5sigRecurring999", memo: nil),
      outbound_row(status: "confirmed", signature: "5sigOldSend888", memo: "lamport-aaaaaaaaaaaaaaaaaaaa")
    ])

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_redirected_to receipt_transfers_path
    follow_redirect!
    assert_response :success
    assert_match "We can't confirm yet", response.body
    assert_no_match(/5sigRecurring999/, response.body)
    assert_no_match(/5sigOldSend888/, response.body)
  end

  # -- scenario 7b: failures that are NOT unknown-outcome --------------------------

  test "connect-failure on the transfer POST renders the inline error — no reconcile, no money moved" do
    stub_balance("5")
    # WebMock's to_timeout raises Net::OpenTimeout: the connection never
    # opened, the transfer was definitely not sent → Unavailable, not the
    # reconcile path.
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_timeout

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_response :unprocessable_entity
    assert_match "reach the payments service", response.body
    assert_match "no money moved", response.body
    assert_not_requested :get, "#{SDP_URL}/v1/payments/transfers?wallet=#{WALLET_ID}"
    assert_nil @user.reload.transfer_in_flight_at
  end

  test "rate-limited transfer POST renders the inline rejected error and releases the lock" do
    stub_balance("5")
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_return(
      status: 429,
      headers: { "Content-Type" => "application/json" },
      body: { error: { code: "RATE_LIMITED", message: "too many requests" }, meta: {} }.to_json
    )

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_response :unprocessable_entity
    assert_match "rejected this transfer", response.body
    assert_match "no money moved", response.body
    assert_nil @user.reload.transfer_in_flight_at
  end

  test "balance read failure pre-flights to an inline error without touching the transfer endpoint" do
    stub_request(:get, "#{SDP_URL}/v1/payments/wallets/#{WALLET_ID}/balances")
      .to_raise(Errno::ECONNREFUSED)

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_response :unprocessable_entity
    assert_match "read your balance", response.body
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
    assert_nil @user.reload.transfer_in_flight_at
  end

  # -- scenario 8: transaction failed --------------------------------------------

  test "TRANSACTION_FAILED shows a human failed state and releases the lock for a retry" do
    stub_balance("5")
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_return(
      status: 400,
      headers: { "Content-Type" => "application/json" },
      body: { error: { code: "TRANSACTION_FAILED", message: "insufficient lamports" }, meta: {} }.to_json
    )

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_response :unprocessable_entity
    assert_match "transfer failed on-chain", response.body
    assert_match "no money moved", response.body
    assert_nil @user.reload.transfer_in_flight_at

    # Lock is gone — a subsequent send goes straight through.
    stub_transfer_success(signature: "5sigSecondTry333")
    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_redirected_to receipt_transfers_path
    follow_redirect!
    assert_response :success
    assert_match "5sigSecondTry333", response.body
  end

  test "the lock is released after a successful send" do
    stub_balance("5")
    stub_transfer_success

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_redirected_to receipt_transfers_path
    follow_redirect!
    assert_response :success
    assert_nil @user.reload.transfer_in_flight_at
  end

  # -- guards ----------------------------------------------------------------------

  test "sender without a ready wallet is sent home" do
    @user.update!(sdp_wallet_id: nil, wallet_address: nil)

    get new_transfer_path

    assert_redirected_to root_path
    assert_match(/wallet is still being set up/i, flash[:alert])
  end

  private

  def create_wallet_user(name, email, wallet_id, address)
    user = User.create!(name: name, email_address: email, password: "secret123")
    user.update!(sdp_wallet_id: wallet_id, wallet_address: address)
    user
  end

  # --- stubs ---

  def stub_balance(ui_amount)
    stub_request(:get, "#{SDP_URL}/v1/payments/wallets/#{WALLET_ID}/balances").to_return(
      status: 200,
      headers: { "Content-Type" => "application/json" },
      body: {
        data: {
          walletBalances: {
            walletId: WALLET_ID,
            address: ADDRESS,
            balances: [ { token: "SOL", mint: "So111", amount: "0", uiAmount: ui_amount, decimals: 9 } ]
          }
        },
        meta: {}
      }.to_json
    )
  end

  def stub_transfer_success(signature: "5sigTransfer111")
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_return(
      status: 201,
      headers: { "Content-Type" => "application/json" },
      body: {
        data: {
          transfer: {
            id: "tr_1", direction: "outbound", status: "confirmed", signature: signature,
            token: "SOL", amount: "1", source: WALLET_ID, destination: RECIPIENT_ADDRESS
          }
        },
        meta: {}
      }.to_json
    )
  end

  # Read-timeout: the request reached SDP but no response arrived — outcome
  # unknown, reconcile runs. Captures the memo the controller generated so
  # list stubs can echo it back (the controller's memo is random per attempt).
  def stub_transfer_read_timeout
    @sent_memo = nil
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers")
      .with { |req| @sent_memo = JSON.parse(req.body)["memo"]; true }
      .to_raise(Net::ReadTimeout)
  end

  # List response built lazily at request time, echoing the captured memo —
  # simulating SDP having recorded our timed-out transfer.
  def stub_transfer_list_echoing_memo(status:, signature:)
    stub_request(:get, "#{SDP_URL}/v1/payments/transfers")
      .with(query: { "wallet" => WALLET_ID })
      .to_return do |_request|
        {
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: { data: { transfers: [ outbound_row(status: status, signature: signature, memo: @sent_memo) ] }, meta: {} }.to_json
        }
      end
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

  def outbound_row(status:, signature:, amount: "1", destination: RECIPIENT_ADDRESS,
                   created_at: Time.current.iso8601, memo: nil)
    {
      id: "tr_listed", direction: "outbound", status: status, signature: signature,
      token: "SOL", amount: amount, source: WALLET_ID, destination: destination,
      memo: memo, createdAt: created_at
    }
  end
end
