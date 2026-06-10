# frozen_string_literal: true

require "bigdecimal"

# One tick of one recurring payment: claim the current period, then make at
# most ONE SDP transfer for it (KTD6 — no idempotency key upstream, so the
# claim row is our idempotency).
#
# Order of operations is the whole point:
#
#   1. Re-read the schedule fresh — a cancel/pause that landed after enqueue
#      must win (cancel race). Not active → do nothing, silently.
#   2. Not due yet → do nothing (a stray enqueue must not fire early).
#   3. CLAIM: insert the (schedule, period_index) execution row. The unique
#      index makes a duplicate tick's insert raise RecordNotUnique → another
#      tick owns this period → abort with zero SDP calls.
#   4. Pre-flight the balance. Insufficient (or unreadable) → the execution
#      fails WITHOUT calling the transfer endpoint.
#   5. create_transfer — synchronous, NEVER retried. Timeout/Unavailable/
#      TransactionFailed all mark the execution failed; the period is spent
#      (no retry within it — the claim row stays).
#
# Failure accounting: every failed execution increments consecutive_failures;
# the third pauses the schedule (banner state, resumable). Success resets the
# counter. next_run_at advances to the next period boundary either way, so
# the dispatcher stops re-enqueuing a handled period.
class RecurringTickJob < ApplicationJob
  queue_as :default

  discard_on ActiveJob::DeserializationError # schedule deleted — nothing to do

  # Held back from the spendable balance so the transfer can pay its own
  # network fee (~5000 lamports), mirroring TransfersController.
  FEE_BUFFER = BigDecimal("0.000005")

  def perform(schedule)
    schedule = RecurringPayment.find_by(id: schedule.id) # fresh status (cancel race)
    return unless schedule&.active?
    return if schedule.next_run_at.nil? || schedule.next_run_at > Time.current

    period = schedule.period_index
    execution = claim(schedule, period)
    return unless execution # another tick already owns this period

    execute(schedule, execution)
  end

  private

  # Insert the period row — THE idempotency gate. nil means already claimed.
  def claim(schedule, period)
    schedule.executions.create!(period_index: period, status: "pending")
  rescue ActiveRecord::RecordNotUnique
    nil
  end

  def execute(schedule, execution)
    amount = BigDecimal(schedule.amount)
    balance = read_sol_balance(schedule.user)

    if balance.nil?
      return record_failure(schedule, execution, "Couldn't read the wallet balance — skipped this payment.")
    elsif amount + FEE_BUFFER > BigDecimal(balance.to_s)
      return record_failure(
        schedule, execution,
        "Not enough SOL — balance is #{balance} SOL, needed #{(amount + FEE_BUFFER).to_s('F')} including the network fee."
      )
    end

    transfer = Sdp.client.create_transfer(
      source: schedule.user.sdp_wallet_id,
      destination: schedule.recipient.wallet_address,
      amount: schedule.amount
    )
    record_success(schedule, execution, transfer)
  rescue Sdp::TransactionFailed, Sdp::Timeout, Sdp::Unavailable => e
    record_failure(schedule, execution, e.message)
  end

  def record_success(schedule, execution, transfer)
    execution.update!(status: "confirmed", signature: transfer.signature, executed_at: Time.current)
    schedule.update!(
      consecutive_failures: 0,
      next_run_at: schedule.boundary_after(execution.period_index)
    )
  end

  def record_failure(schedule, execution, message)
    execution.update!(status: "failed", error_message: message, executed_at: Time.current)

    failures = schedule.consecutive_failures + 1
    schedule.update!(
      consecutive_failures: failures,
      status: failures >= RecurringPayment::MAX_CONSECUTIVE_FAILURES ? "paused" : schedule.status,
      next_run_at: schedule.boundary_after(execution.period_index) # period is spent — no retry within it
    )
  end

  # SOL ui_amount string, or nil when unknown (SDP unreachable or the SOL row
  # missing — upstream swallows RPC failures; nil must never read as 0).
  def read_sol_balance(user)
    balances = Sdp.client.balances(user.sdp_wallet_id)
    sol = balances.find { |b| b[:token] == "SOL" }
    sol && sol[:ui_amount]
  rescue Sdp::Error
    nil
  end
end
