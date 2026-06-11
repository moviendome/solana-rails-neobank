# frozen_string_literal: true

require "bigdecimal"

# P2P send between app users — the three-state transfer experience (KTD6).
#
#   processing → confirmed (explorer-link proof) | failed (human message)
#
# Integrity rules, in order:
#
#   1. Validate cheap things first (recipient exists, ≠ self, wallet ready,
#      amount > 0) with ZERO SDP calls.
#   2. Acquire the per-user in-flight lock (TransferLock — atomic UPDATE).
#      A concurrent second submit is rejected without touching SDP at all.
#   3. Pre-flight: amount + Sdp::Sol.fee_buffer must fit in the live balance, else an
#      inline error — the transfer endpoint is never called.
#   4. create_transfer is synchronous and NEVER retried. On Sdp::Timeout the
#      outcome is unknown: reconcile via list_transfers (match destination +
#      amount on a recent row) before telling the user anything, and only
#      release the lock after reconciliation completes (ensure).
class TransfersController < ApplicationController
  before_action :require_ready_wallet

  # When reconciling after a timeout, a listed transfer only counts as "ours"
  # if it was created at/after our attempt started — minus this allowance for
  # clock skew between the app and SDP.
  RECONCILE_CLOCK_SKEW = 30.seconds

  def new
    load_form
    @amount = params[:amount]
    @recipient_id = params[:recipient_id]

    if params[:max].present? && @balance.present?
      max = @balance - Sdp::Sol.fee_buffer
      @amount = max.positive? ? Sdp::Sol.format(max) : "0"
    end
  end

  def create
    @recipient = User.find_by(id: params[:recipient_id])
    amount = parse_amount(params[:amount])

    # --- validation: no SDP calls happen before this block passes ----------
    if @recipient.nil?
      return redirect_to new_transfer_path, alert: "Choose who you want to pay."
    elsif @recipient == Current.user
      return redirect_to new_transfer_path, alert: "You can't send money to yourself."
    elsif !@recipient.wallet_ready?
      return redirect_to new_transfer_path, alert: "That account's wallet isn't ready yet — pick someone else."
    elsif amount.nil? || !amount.positive?
      return redirect_to new_transfer_path(recipient_id: @recipient.id), alert: "Enter an amount greater than zero."
    end

    # --- in-flight lock: a concurrent send makes zero further SDP calls ----
    lock_token = TransferLock.acquire(Current.user)
    unless lock_token
      return redirect_to new_transfer_path,
        alert: "A transfer is already in progress — give it a few seconds to finish."
    end

    begin
      send_money(@recipient, amount)
    ensure
      # Released only after the outcome is known — including the timeout
      # reconcile, which runs inside send_money. The token guarantees we
      # never clear a lock someone else re-acquired after ours went stale.
      TransferLock.release(Current.user, lock_token)
    end
  end

  # GET /transfers/receipt — renders the outcome stashed by redirect_to_receipt.
  # Refreshing or revisiting without a fresh receipt returns to the form.
  def receipt
    data = flash[:transfer_receipt]
    return redirect_to new_transfer_path if data.blank?

    @recipient = User.find_by(id: data["recipient_id"])
    return redirect_to new_transfer_path if @recipient.nil?

    @amount = data["amount"]
    @signature = data["signature"]
    case data["outcome"]
    when "confirmed" then render :confirmed
    when "pending" then render :pending
    else render :unknown
    end
  end

  private

  def send_money(recipient, amount)
    @balance = read_sol_balance

    # Pre-flight: never hand SDP a transfer that can't pay its own fee.
    if @balance.nil?
      return render_form_again(error: "We couldn't read your balance — try again in a moment.")
    elsif amount + Sdp::Sol.fee_buffer > @balance
      return render_form_again(
        error: "Not enough SOL — you have #{Sdp::Sol.format(@balance)} SOL and need " \
               "#{Sdp::Sol.format(amount + Sdp::Sol.fee_buffer)} including the network fee. Try “Send max”."
      )
    end

    @amount = Sdp::Sol.format(amount)
    attempt_started_at = Time.current
    transfer = Sdp.client.create_transfer(
      source: Current.user.sdp_wallet_id,
      destination: recipient.wallet_address,
      amount: @amount
    )
    redirect_to_receipt(:confirmed, recipient: recipient, amount: @amount, signature: transfer.signature)
  rescue Sdp::Timeout
    reconcile_after_timeout(recipient, amount, attempt_started_at)
  rescue Sdp::TransactionFailed => e
    render_form_again(error: "The transfer failed on-chain — no money moved. (#{e.message}) You can try again.")
  rescue Sdp::Unavailable
    render_form_again(error: "We couldn't reach the payments service — no money moved. Try again in a moment.")
  end

  # The create call timed out: the outcome is UNKNOWN and we must not retry
  # blindly (no idempotency key upstream). Look for our transfer in the list.
  def reconcile_after_timeout(recipient, amount, attempt_started_at)
    match = find_recent_matching_transfer(recipient, amount, attempt_started_at)

    formatted = Sdp::Sol.format(amount)
    case match&.dig(:status)
    when "confirmed", "finalized"
      redirect_to_receipt(:confirmed, recipient: recipient, amount: formatted, signature: match[:signature])
    when "processing"
      redirect_to_receipt(:pending, recipient: recipient, amount: formatted)
    else
      redirect_to_receipt(:unknown, recipient: recipient, amount: formatted)
    end
  end

  # Turbo requires form submissions to answer with a redirect — rendering the
  # outcome page directly leaves the browser sitting on the form. PRG: stash
  # the receipt in flash, redirect, render it from the GET.
  def redirect_to_receipt(outcome, recipient:, amount:, signature: nil)
    flash[:transfer_receipt] = {
      "outcome" => outcome.to_s,
      "recipient_id" => recipient.id,
      "amount" => amount,
      "signature" => signature
    }
    redirect_to receipt_transfers_path, status: :see_other
  end

  def find_recent_matching_transfer(recipient, amount, attempt_started_at)
    rows = Sdp.client.list_transfers(wallet: Current.user.sdp_wallet_id)
    recurring_signatures = own_recurring_signatures
    rows.find { |row| matches_our_send?(row, recipient, amount, attempt_started_at, recurring_signatures) }
  rescue Sdp::Error
    nil # reconcile read failed too — treat as "nothing found", user decides
  end

  def matches_our_send?(row, recipient, amount, attempt_started_at, recurring_signatures)
    return false unless %w[processing confirmed finalized].include?(row[:status])
    return false unless [ recipient.wallet_address, recipient.sdp_wallet_id ].include?(row[:destination])
    return false unless same_amount?(row[:amount], amount)
    # A row fired by one of our recurring schedules can look identical —
    # never claim it as this manual send.
    return false if row[:signature].present? && recurring_signatures.include?(row[:signature])

    created_during_attempt?(row[:created_at], attempt_started_at)
  end

  def same_amount?(listed, amount)
    BigDecimal(listed.to_s) == amount
  rescue ArgumentError, TypeError
    false
  end

  # Only rows created at/after our attempt (minus clock-skew allowance) can
  # be ours. Rows without a parseable timestamp are dropped — an old row
  # must never masquerade as this send.
  def created_during_attempt?(created_at, attempt_started_at)
    return false if created_at.blank?

    timestamp = Time.zone.parse(created_at.to_s)
    timestamp.present? && timestamp >= attempt_started_at - RECONCILE_CLOCK_SKEW
  rescue ArgumentError
    false
  end

  # Signatures of the current user's recurring executions — one query.
  def own_recurring_signatures
    RecurringExecution
      .joins(:recurring_payment)
      .where(recurring_payments: { user_id: Current.user.id })
      .where.not(signature: nil)
      .pluck(:signature)
  end

  # --- form plumbing --------------------------------------------------------

  def load_form
    @recipients = recipients
    @balance ||= read_sol_balance
  end

  # Re-render the form inline (validation/pre-flight/failed states). Balance
  # was already fetched in send_money — load_form keeps it.
  def render_form_again(error:)
    load_form
    @recipient_id = @recipient&.id
    @amount = params[:amount]
    @error = error
    render :new, status: :unprocessable_entity
  end

  # Everyone you can pay: other users whose custody wallet is provisioned.
  def recipients
    User.wallet_ready.where.not(id: Current.user.id).order(:name)
  end

  def parse_amount(raw)
    return nil if raw.blank?

    BigDecimal(raw.to_s)
  rescue ArgumentError
    nil
  end

  # SOL balance as a BigDecimal, or nil when unknown (Sdp::Sol returns nil
  # on unreachable SDP / missing SOL row; never read as 0). Kept numeric for
  # math — views format it with Sdp::Sol.format.
  def read_sol_balance
    Sdp::Sol.read_balance(Current.user.sdp_wallet_id)
  end
end
