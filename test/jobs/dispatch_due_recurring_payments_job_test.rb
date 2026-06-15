# frozen_string_literal: true

require "test_helper"

class DispatchDueRecurringPaymentsJobTest < ActiveJob::TestCase
  setup do
    @payer = users(:one)
    @payer.update!(sdp_wallet_id: "wal_payer", wallet_address: "PayerAddr111", sdp_provisioning_state: "ready")
    @recipient = users(:two)
    @recipient.update!(sdp_wallet_id: "wal_recipient", wallet_address: "RecipientAddr222", sdp_provisioning_state: "ready")
  end

  test "enqueues one tick per due schedule and skips the rest" do
    due = create_schedule
    due.update_columns(next_run_at: 1.minute.ago)

    create_schedule # not due yet (next_run_at one hour out)

    paused = create_schedule
    paused.update_columns(next_run_at: 1.minute.ago, status: "paused")

    DispatchDueRecurringPaymentsJob.perform_now

    assert_enqueued_jobs 1, only: RecurringTickJob
    assert_enqueued_with(job: RecurringTickJob, args: [ due ])
  end

  private

  def create_schedule
    RecurringPayment.create!(user: @payer, recipient: @recipient, amount: "1", interval_seconds: 3600)
  end
end
