# frozen_string_literal: true

require "test_helper"

class RecurringPaymentTest < ActiveSupport::TestCase
  setup do
    @payer = users(:one)
    @payer.update!(sdp_wallet_id: "wal_payer", wallet_address: "PayerAddr111", sdp_provisioning_state: "ready")
    @recipient = users(:two)
    @recipient.update!(sdp_wallet_id: "wal_recipient", wallet_address: "RecipientAddr222", sdp_provisioning_state: "ready")
  end

  teardown do
    Rails.configuration.x.demo_fast_intervals = nil
  end

  def build_schedule(**overrides)
    RecurringPayment.new(
      { user: @payer, recipient: @recipient, amount: "1", interval_seconds: 3600 }.merge(overrides)
    )
  end

  # -- scenario 8: interval validation -----------------------------------------

  test "a 30-second interval is rejected without the demo flag" do
    schedule = build_schedule(interval_seconds: 30)

    assert_not schedule.valid?
    assert_match(/at least/i, schedule.errors[:interval_seconds].join)
  end

  test "a 30-second interval is accepted with the demo flag" do
    Rails.configuration.x.demo_fast_intervals = true
    schedule = build_schedule(interval_seconds: 30)

    assert schedule.valid?
  end

  test "below the demo floor is rejected even with the demo flag" do
    Rails.configuration.x.demo_fast_intervals = true
    schedule = build_schedule(interval_seconds: 5)

    assert_not schedule.valid?
  end

  test "a demo-interval schedule stays updatable after the demo flag is turned off" do
    Rails.configuration.x.demo_fast_intervals = true
    schedule = build_schedule(interval_seconds: 10)
    schedule.save!

    # Restart without DEMO_FAST_INTERVALS: persisted schedules must still be
    # cancellable and tickable (the interval floor only applies on create).
    Rails.configuration.x.demo_fast_intervals = nil

    assert schedule.update(next_run_at: schedule.boundary_after(schedule.period_index)),
           schedule.errors.full_messages.join(", ")
    assert schedule.update(status: "cancelled"), schedule.errors.full_messages.join(", ")
    assert_equal "cancelled", schedule.reload.status
  end

  test "an hourly interval is always fine" do
    assert build_schedule(interval_seconds: 3600).valid?

    Rails.configuration.x.demo_fast_intervals = true
    assert build_schedule(interval_seconds: 3600).valid?
  end

  # -- amount and recipient validation -------------------------------------------

  test "amount must be a positive decimal string" do
    assert_not build_schedule(amount: "0").valid?
    assert_not build_schedule(amount: "-1").valid?
    assert_not build_schedule(amount: "abc").valid?
    assert_not build_schedule(amount: nil).valid?
    assert build_schedule(amount: "0.5").valid?
  end

  test "recipient can't be yourself" do
    schedule = build_schedule(recipient: @payer)

    assert_not schedule.valid?
    assert_match(/yourself/, schedule.errors[:recipient].join)
  end

  test "recipient must have a ready wallet" do
    @recipient.update!(sdp_wallet_id: nil, wallet_address: nil, sdp_provisioning_state: "pending")
    schedule = build_schedule

    assert_not schedule.valid?
    assert_match(/wallet/, schedule.errors[:recipient].join)
  end

  # -- period math -----------------------------------------------------------------

  test "next_run_at defaults to one interval after creation" do
    schedule = build_schedule
    schedule.save!

    assert_in_delta Time.current + 1.hour, schedule.next_run_at, 5.seconds
  end

  test "period_index is whole intervals elapsed since created_at" do
    schedule = build_schedule
    schedule.save!
    schedule.update_columns(created_at: 90.minutes.ago)
    schedule.reload

    assert_equal 1, schedule.period_index
    assert_equal 0, schedule.period_index(schedule.created_at + 59.minutes)
    assert_equal 2, schedule.period_index(schedule.created_at + 2.hours)
  end

  test "boundary_after points at the start of the following period" do
    schedule = build_schedule
    schedule.save!

    assert_in_delta schedule.created_at + 2.hours, schedule.boundary_after(1), 0.001
  end

  # -- due scope ----------------------------------------------------------------------

  test "due covers only active schedules whose next_run_at has passed" do
    due = build_schedule.tap(&:save!)
    due.update_columns(next_run_at: 1.minute.ago)

    not_yet = build_schedule.tap(&:save!) # next_run_at one hour out

    paused = build_schedule.tap(&:save!)
    paused.update_columns(next_run_at: 1.minute.ago, status: "paused")

    cancelled = build_schedule.tap(&:save!)
    cancelled.update_columns(next_run_at: 1.minute.ago, status: "cancelled")

    assert_includes RecurringPayment.due, due
    assert_not_includes RecurringPayment.due, not_yet
    assert_not_includes RecurringPayment.due, paused
    assert_not_includes RecurringPayment.due, cancelled
  end

  # -- presentation ----------------------------------------------------------------------

  test "humanized_interval reads naturally" do
    assert_equal "every hour", build_schedule(interval_seconds: 3600).humanized_interval
    assert_equal "every 30 seconds", build_schedule(interval_seconds: 30).humanized_interval
    assert_equal "every day", build_schedule(interval_seconds: 86_400).humanized_interval
  end

  test "duplicate execution claim for the same period raises RecordNotUnique" do
    schedule = build_schedule.tap(&:save!)
    schedule.executions.create!(period_index: 1)

    assert_raises(ActiveRecord::RecordNotUnique) do
      schedule.executions.create!(period_index: 1)
    end
  end
end
