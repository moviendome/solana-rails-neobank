# frozen_string_literal: true

require "test_helper"

class RecurringPaymentsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = create_wallet_user("Payer", "payer@example.com", "wal_payer", "PayerAddr111")
    @recipient = create_wallet_user("Lana Landlord", "lana@example.com", "wal_landlord", "LandlordAddr222")
    sign_in_as @user
  end

  teardown do
    Rails.configuration.x.demo_fast_intervals = nil
  end

  # -- scenario 9: create happy path -------------------------------------------

  test "creating a schedule sets it active with next_run_at one interval out" do
    assert_difference -> { RecurringPayment.count }, 1 do
      post recurring_payments_path, params: {
        recipient_id: @recipient.id, amount: "0.1", interval_seconds: 3600
      }
    end

    assert_redirected_to recurring_payments_path
    schedule = RecurringPayment.last
    assert_equal @user, schedule.user
    assert_equal @recipient, schedule.recipient
    assert_equal "0.1", schedule.amount
    assert_equal 3600, schedule.interval_seconds
    assert_equal "active", schedule.status
    assert_equal 0, schedule.consecutive_failures
    assert_in_delta Time.current + 1.hour, schedule.next_run_at, 5.seconds
  end

  test "creating with a sub-minimum interval is rejected without the demo flag" do
    assert_no_difference -> { RecurringPayment.count } do
      post recurring_payments_path, params: {
        recipient_id: @recipient.id, amount: "0.1", interval_seconds: 30
      }
    end

    assert_response :unprocessable_entity
    assert_match(/at least/i, response.body)
  end

  test "self as recipient is rejected" do
    assert_no_difference -> { RecurringPayment.count } do
      post recurring_payments_path, params: {
        recipient_id: @user.id, amount: "0.1", interval_seconds: 3600
      }
    end

    assert_response :unprocessable_entity
    assert_match(/yourself/i, response.body)
  end

  test "a wallet-less recipient is rejected" do
    walletless = User.create!(name: "Wally", email_address: "wally@example.com", password: "secret123")

    assert_no_difference -> { RecurringPayment.count } do
      post recurring_payments_path, params: {
        recipient_id: walletless.id, amount: "0.1", interval_seconds: 3600
      }
    end

    assert_response :unprocessable_entity
    assert_match(/wallet/i, response.body)
  end

  # -- cancel ----------------------------------------------------------------------

  test "cancel sets the status and shows the in-progress caveat" do
    schedule = create_schedule

    patch cancel_recurring_payment_path(schedule)

    assert_redirected_to recurring_payments_path
    assert_equal "cancelled", schedule.reload.status
    assert_match(/in-progress payment will still complete/, flash[:notice])
  end

  test "cancelling someone else's schedule 404s" do
    other = create_wallet_user("Other", "other@example.com", "wal_other", "OtherAddr333")
    schedule = RecurringPayment.create!(user: other, recipient: @recipient, amount: "1", interval_seconds: 3600)

    patch cancel_recurring_payment_path(schedule)

    assert_response :not_found
    assert_equal "active", schedule.reload.status
  end

  # -- resume ----------------------------------------------------------------------

  test "resume reactivates a paused schedule and resets the failure counter" do
    schedule = create_schedule
    schedule.update_columns(status: "paused", consecutive_failures: 3)

    patch resume_recurring_payment_path(schedule)

    assert_redirected_to recurring_payments_path
    schedule.reload
    assert_equal "active", schedule.status
    assert_equal 0, schedule.consecutive_failures
    assert schedule.next_run_at.future?
  end

  test "resume on an active schedule is a no-op with an alert" do
    schedule = create_schedule

    patch resume_recurring_payment_path(schedule)

    assert_redirected_to recurring_payments_path
    assert_match(/only a paused/i, flash[:alert])
  end

  # -- index ----------------------------------------------------------------------

  test "index lists recipient, amount, interval, status, last result, and next run" do
    schedule = create_schedule
    schedule.executions.create!(period_index: 1, status: "confirmed", signature: "5sigRecurIdx111", executed_at: Time.current)

    get recurring_payments_path

    assert_response :success
    assert_match "Lana Landlord", response.body
    assert_match "0.5 SOL", response.body
    assert_match "every hour", response.body
    assert_match "Active", response.body
    assert_match "https://explorer.solana.com/tx/5sigRecurIdx111?cluster=devnet", response.body
    assert_match "Next:", response.body
    assert_match "Cancel", response.body
  end

  test "index shows the paused banner with a resume button" do
    schedule = create_schedule
    schedule.update_columns(status: "paused", consecutive_failures: 3)
    schedule.executions.create!(period_index: 1, status: "failed", error_message: "Not enough SOL", executed_at: Time.current)

    get recurring_payments_path

    assert_response :success
    assert_match "Paused", response.body
    assert_match "Not enough SOL", response.body
    assert_match "Resume", response.body
  end

  test "a cancelled schedule shows no cancel button" do
    schedule = create_schedule
    schedule.update_columns(status: "cancelled")

    get recurring_payments_path

    assert_response :success
    assert_match "Cancelled", response.body
    assert_no_match(/>Cancel</, response.body)
  end

  # -- demo flag in the form ---------------------------------------------------------

  test "seconds-scale interval options only appear behind the demo flag" do
    get new_recurring_payment_path
    assert_no_match(/Every 30 seconds/, response.body)

    Rails.configuration.x.demo_fast_intervals = true
    get new_recurring_payment_path
    assert_match(/Every 30 seconds \(demo\)/, response.body)
  end

  # -- guard ---------------------------------------------------------------------------

  test "user without a ready wallet is sent home" do
    @user.update!(sdp_wallet_id: nil, wallet_address: nil)

    get recurring_payments_path

    assert_redirected_to root_path
  end

  private

  def create_wallet_user(name, email, wallet_id, address)
    user = User.create!(name: name, email_address: email, password: "secret123")
    user.update!(sdp_wallet_id: wallet_id, wallet_address: address)
    user
  end

  def create_schedule
    RecurringPayment.create!(user: @user, recipient: @recipient, amount: "0.5", interval_seconds: 3600)
  end
end
