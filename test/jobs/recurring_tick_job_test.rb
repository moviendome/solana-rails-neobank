# frozen_string_literal: true

require "test_helper"
require "webmock/minitest"

# Built TEST-FIRST (plan U6 execution note): each tick behavior — claim,
# race, pause — got its failing test before the implementation.
class RecurringTickJobTest < ActiveJob::TestCase
  SDP_URL = ENV.fetch("SDP_API_BASE_URL") # http://127.0.0.1:8787 (test_helper)
  WALLET_ID = "wal_payer"
  ADDRESS = "PayerPubKey11111111111111111111111"
  RECIPIENT_WALLET_ID = "wal_landlord"
  RECIPIENT_ADDRESS = "LandlordPubKey2222222222222222222"

  setup do
    @payer = create_wallet_user("Payer", "payer@example.com", WALLET_ID, ADDRESS)
    @landlord = create_wallet_user("Lana Landlord", "lana@example.com", RECIPIENT_WALLET_ID, RECIPIENT_ADDRESS)
  end

  teardown { WebMock.reset! }

  # -- scenario 1: due active schedule fires exactly once -----------------------

  test "due tick claims its period, fires exactly one SDP transfer, and confirms the execution" do
    schedule = due_schedule(amount: "1", interval: 3600, age: 90.minutes)
    schedule.update_column(:consecutive_failures, 2) # success must reset this
    stub_balance("5")
    stub_transfer_success(signature: "5sigRecurring111")

    RecurringTickJob.perform_now(schedule)

    assert_equal 1, schedule.executions.count
    execution = schedule.executions.first
    assert_equal "confirmed", execution.status
    assert_equal "5sigRecurring111", execution.signature
    assert_equal 1, execution.period_index # 90 minutes / 1 hour → period 1
    assert_not_nil execution.executed_at

    schedule.reload
    assert_equal 0, schedule.consecutive_failures
    # next_run_at advances to the boundary after the claimed period.
    assert_in_delta schedule.created_at + 2.hours, schedule.next_run_at, 1.second

    assert_requested(:post, "#{SDP_URL}/v1/payments/transfers", times: 1) do |req|
      body = JSON.parse(req.body)
      body["source"] == WALLET_ID && body["destination"] == RECIPIENT_ADDRESS &&
        body["amount"] == "1" && body["token"] == "SOL"
    end
  end

  # -- scenario 2: duplicate tick for the same period ----------------------------

  test "duplicate tick for an already-claimed period makes no SDP call and no second row" do
    schedule = due_schedule(amount: "1", interval: 3600, age: 90.minutes)
    schedule.executions.create!(period_index: 1, status: "pending") # first tick's claim
    # No WebMock stubs registered: ANY HTTP attempt would error the test.

    RecurringTickJob.perform_now(schedule)

    assert_equal 1, schedule.executions.count
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
    assert_not_requested :get, "#{SDP_URL}/v1/payments/wallets/#{WALLET_ID}/balances"
  end

  # -- scenario 3: cancel race ----------------------------------------------------

  test "schedule cancelled after enqueue but before perform claims nothing and calls nothing" do
    schedule = due_schedule(amount: "1", interval: 3600, age: 90.minutes)
    stale_copy = RecurringPayment.find(schedule.id) # what the job was enqueued with
    schedule.update!(status: "cancelled")           # user cancels in the gap

    RecurringTickJob.perform_now(stale_copy)

    assert_equal 0, schedule.executions.count
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
    assert_not_requested :get, "#{SDP_URL}/v1/payments/wallets/#{WALLET_ID}/balances"
  end

  # -- scenario 4: pre-flight balance --------------------------------------------

  test "insufficient balance fails the execution without calling the transfer endpoint" do
    schedule = due_schedule(amount: "1", interval: 3600, age: 90.minutes)
    stub_balance("1") # 1 + fee buffer > 1

    RecurringTickJob.perform_now(schedule)

    execution = schedule.executions.first
    assert_equal "failed", execution.status
    assert_match(/not enough sol/i, execution.error_message)
    assert_equal 1, schedule.reload.consecutive_failures
    assert_equal "active", schedule.status
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
  end

  test "unreadable balance fails the execution without calling the transfer endpoint" do
    schedule = due_schedule(amount: "1", interval: 3600, age: 90.minutes)
    stub_request(:get, "#{SDP_URL}/v1/payments/wallets/#{WALLET_ID}/balances").to_timeout

    RecurringTickJob.perform_now(schedule)

    execution = schedule.executions.first
    assert_equal "failed", execution.status
    assert_equal 1, schedule.reload.consecutive_failures
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
  end

  # -- scenario 5: three consecutive failures pause the schedule -------------------

  test "third consecutive failure pauses the schedule" do
    schedule = due_schedule(amount: "1", interval: 3600, age: 90.minutes)
    schedule.update_column(:consecutive_failures, 2)
    stub_balance("0.5") # another pre-flight failure → third strike

    RecurringTickJob.perform_now(schedule)

    schedule.reload
    assert_equal 3, schedule.consecutive_failures
    assert_equal "paused", schedule.status
  end

  test "a due paused schedule's tick fires nothing" do
    schedule = due_schedule(amount: "1", interval: 3600, age: 90.minutes)
    schedule.update!(status: "paused")
    # No stubs: any HTTP attempt would fail the test.

    RecurringTickJob.perform_now(schedule)

    assert_equal 0, schedule.executions.count
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
    assert_not_requested :get, "#{SDP_URL}/v1/payments/wallets/#{WALLET_ID}/balances"
  end

  # -- scenario 6: success resets the failure counter ------------------------------

  test "a success after failures resets consecutive_failures to zero" do
    schedule = due_schedule(amount: "1", interval: 3600, age: 90.minutes)
    schedule.update_column(:consecutive_failures, 2)
    stub_balance("5")
    stub_transfer_success

    RecurringTickJob.perform_now(schedule)

    assert_equal 0, schedule.reload.consecutive_failures
    assert_equal "active", schedule.status
  end

  # -- scenario 7: SDP failures during the transfer ---------------------------------

  test "TransactionFailed marks the execution failed with the SDP message" do
    schedule = due_schedule(amount: "1", interval: 3600, age: 90.minutes)
    stub_balance("5")
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_return(
      status: 400,
      headers: { "Content-Type" => "application/json" },
      body: { error: { code: "TRANSACTION_FAILED", message: "insufficient lamports" }, meta: {} }.to_json
    )

    RecurringTickJob.perform_now(schedule)

    execution = schedule.executions.first
    assert_equal "failed", execution.status
    assert_match(/insufficient lamports/, execution.error_message)
    assert_equal 1, schedule.reload.consecutive_failures
  end

  test "Timeout marks the execution failed with exactly one create call — no retry within the period" do
    schedule = due_schedule(amount: "1", interval: 3600, age: 90.minutes)
    stub_balance("5")
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_timeout

    RecurringTickJob.perform_now(schedule)

    execution = schedule.executions.first
    assert_equal "failed", execution.status
    assert_equal 1, schedule.reload.consecutive_failures
    assert_requested :post, "#{SDP_URL}/v1/payments/transfers", times: 1

    # A second tick inside the same period collides with the claimed row.
    WebMock.reset!
    RecurringTickJob.perform_now(schedule)
    assert_equal 1, schedule.executions.count
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
  end

  test "a 429 RATE_LIMITED marks the execution failed and advances next_run_at — the period never wedges" do
    schedule = due_schedule(amount: "1", interval: 3600, age: 90.minutes)
    stub_balance("5")
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_return(
      status: 429,
      headers: { "Content-Type" => "application/json" },
      body: { error: { code: "RATE_LIMITED", message: "Too many requests" }, meta: {} }.to_json
    )

    RecurringTickJob.perform_now(schedule)

    execution = schedule.executions.first
    assert_equal "failed", execution.status
    assert_match(/too many requests/i, execution.error_message)
    schedule.reload
    assert_equal 1, schedule.consecutive_failures
    assert_in_delta schedule.created_at + 2.hours, schedule.next_run_at, 1.second
  end

  test "Unavailable marks the execution failed and counts toward the pause threshold" do
    schedule = due_schedule(amount: "1", interval: 3600, age: 90.minutes)
    schedule.update_column(:consecutive_failures, 2)
    stub_balance("5")
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_raise(Errno::ECONNREFUSED)

    RecurringTickJob.perform_now(schedule)

    assert_equal "failed", schedule.executions.first.status
    schedule.reload
    assert_equal 3, schedule.consecutive_failures
    assert_equal "paused", schedule.status
  end

  # -- scenario 8: cancel landing mid-transfer ---------------------------------------

  test "a schedule cancelled after the claim stays cancelled when the transfer fails" do
    schedule = due_schedule(amount: "1", interval: 3600, age: 90.minutes)
    schedule.update_column(:consecutive_failures, 2) # next failure would normally pause
    stub_balance("5")
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_return do |_request|
      # The user cancels while the transfer call is in flight.
      RecurringPayment.where(id: schedule.id).update_all(status: "cancelled")
      {
        status: 400,
        headers: { "Content-Type" => "application/json" },
        body: { error: { code: "TRANSACTION_FAILED", message: "insufficient lamports" }, meta: {} }.to_json
      }
    end

    RecurringTickJob.perform_now(schedule)

    assert_equal "failed", schedule.executions.first.status
    schedule.reload
    assert_equal "cancelled", schedule.status # never resurrected as paused
    assert_equal 3, schedule.consecutive_failures
  end

  # -- not yet due -------------------------------------------------------------------

  test "a tick before next_run_at claims nothing" do
    schedule = RecurringPayment.create!(
      user: @payer, recipient: @landlord, amount: "1", interval_seconds: 3600
    ) # next_run_at is one hour out

    RecurringTickJob.perform_now(schedule)

    assert_equal 0, schedule.executions.count
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
  end

  private

  def create_wallet_user(name, email, wallet_id, address)
    user = User.create!(name: name, email_address: email, password: "secret123")
    user.update!(sdp_wallet_id: wallet_id, wallet_address: address)
    user
  end

  # A schedule created `age` ago whose current period is due. created_at is
  # backdated so period_index lands deterministically (age 90min / 1h → 1).
  def due_schedule(amount:, interval:, age:)
    schedule = RecurringPayment.create!(
      user: @payer, recipient: @landlord, amount: amount, interval_seconds: interval
    )
    created = age.ago
    schedule.update_columns(created_at: created, next_run_at: created + interval.seconds)
    schedule.reload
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

  def stub_transfer_success(signature: "5sigRecurring999")
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_return(
      status: 201,
      headers: { "Content-Type" => "application/json" },
      body: {
        data: {
          transfer: {
            id: "tr_rec_1", direction: "outbound", status: "confirmed", signature: signature,
            token: "SOL", amount: "1", source: WALLET_ID, destination: RECIPIENT_ADDRESS
          }
        },
        meta: {}
      }.to_json
    )
  end
end
