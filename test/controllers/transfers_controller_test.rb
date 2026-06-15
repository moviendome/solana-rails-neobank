require "test_helper"
require "webmock/minitest"

class TransfersControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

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
    assert_no_match(/recipient_id/, response.body) # flash must not leak as a banner
    assert_match "Money sent", response.body
    assert_match "Rita Recipient", response.body
    assert_match "https://explorer.solana.com/tx/5sigHappyPath111?cluster=devnet", response.body
    assert_requested(:post, "#{SDP_URL}/v1/payments/transfers") do |req|
      body = JSON.parse(req.body)
      body["source"] == WALLET_ID && body["destination"] == RECIPIENT_ADDRESS &&
        body["amount"] == "1.0" && body["token"] == "SOL"
    end
  end

  test "every send persists an engine transfer row carrying its reconcile memo token" do
    stub_balance("5")
    stub_transfer_success(signature: "5sigPersisted111")

    assert_difference -> { Solrengine::Sdp::Transfer.count }, 1 do
      post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }
    end

    transfer = Solrengine::Sdp::Transfer.last
    assert_equal "confirmed", transfer.status
    assert_equal "5sigPersisted111", transfer.signature
    assert_equal WALLET_ID, transfer.source_wallet_id
    assert_equal RECIPIENT_ADDRESS, transfer.destination
    assert_match(/\Asdp-/, transfer.memo_token)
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

  # -- scenario 7: timeout → unknown row, engine reconciles out-of-band ---------
  #
  # The create POST is NEVER retried (no idempotency key upstream). A read
  # timeout leaves the outcome genuinely unknown: the engine marks the
  # persisted row "unknown" and TrackTransferJob reconciles it by memo token
  # outside the request. The receipt is honest about the limbo.

  test "timeout marks the row unknown, shows the can't-confirm receipt, and hands off to TrackTransferJob" do
    stub_balance("5")
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_raise(Net::ReadTimeout)

    assert_enqueued_with(job: Solrengine::Sdp::TrackTransferJob) do
      post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }
    end

    assert_redirected_to receipt_transfers_path
    follow_redirect!
    assert_response :success
    assert_match "We can't confirm yet", response.body
    assert_match "Don't send it again", response.body
    assert_requested :post, "#{SDP_URL}/v1/payments/transfers", times: 1

    transfer = Solrengine::Sdp::Transfer.last
    assert_equal "unknown", transfer.status
    assert_nil @user.reload.transfer_in_flight_at # lock never waits on the reconcile
  end

  test "the receipt renders the row's CURRENT state — a reconciled row shows the confirmation" do
    stub_balance("5")
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_raise(Net::ReadTimeout)

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }
    assert_redirected_to receipt_transfers_path

    # TrackTransferJob settles the row before the user lands on the receipt
    # (simulated here — the job's own behavior is covered in the engine gem).
    Solrengine::Sdp::Transfer.last.update!(status: "confirmed", signature: "5sigReconciled222")

    follow_redirect!
    assert_response :success
    assert_match "Money sent", response.body
    assert_match "https://explorer.solana.com/tx/5sigReconciled222?cluster=devnet", response.body
  end

  # -- scenario 7b: failures that are NOT unknown-outcome --------------------------

  test "connect-failure on the transfer POST renders the inline error — no money moved" do
    stub_balance("5")
    # WebMock's to_timeout raises Net::OpenTimeout: the connection never
    # opened, the transfer was definitely not sent → settled failed "unsent:",
    # never the unknown/reconcile path.
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_timeout

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_response :unprocessable_entity
    assert_match "reach the payments service", response.body
    assert_match "no money moved", response.body
    assert_not_requested :get, "#{SDP_URL}/v1/payments/transfers?wallet=#{WALLET_ID}"
    assert_equal "failed", Solrengine::Sdp::Transfer.last.status
    assert_match(/\Aunsent:/, Solrengine::Sdp::Transfer.last.sdp_error)
    assert_nil @user.reload.transfer_in_flight_at
  end

  test "rate-limited transfer POST renders the inline failed error and releases the lock" do
    stub_balance("5")
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_return(
      status: 429,
      headers: { "Content-Type" => "application/json" },
      body: { error: { code: "RATE_LIMITED", message: "too many requests" }, meta: {} }.to_json
    )

    post transfers_path, params: { recipient_id: @recipient.id, amount: "1" }

    assert_response :unprocessable_entity
    assert_match "go through — no money moved", response.body
    assert_match "no money moved", response.body
    assert_match "too many requests", response.body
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
    assert_match "go through — no money moved", response.body
    assert_match "insufficient lamports", response.body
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
    @user.update!(sdp_wallet_id: nil, wallet_address: nil, sdp_provisioning_state: "pending")

    get new_transfer_path

    assert_redirected_to root_path
    assert_match(/wallet is still being set up/i, flash[:alert])
  end

  test "revisiting the receipt without a fresh transfer returns to the form" do
    get receipt_transfers_path

    assert_redirected_to new_transfer_path
  end

  private

  # create_wallet_user comes from WalletTestHelper (test_helper.rb).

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
end
