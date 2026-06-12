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
#   4. create_transfer is synchronous and NEVER retried. Every manual send
#      carries a unique client-generated memo; on Sdp::Timeout the outcome is
#      unknown and we reconcile by looking for that exact memo in
#      list_transfers — positive identification, so a concurrent recurring
#      transfer (same recipient, same amount) can never be claimed as this
#      send. The lock is released only after reconciliation (ensure).
class TransfersController < ApplicationController
  before_action :require_ready_wallet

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
    attempt_memo = "lamport-#{SecureRandom.hex(10)}"
    transfer = Sdp.client.create_transfer(
      source: Current.user.sdp_wallet_id,
      destination: recipient.wallet_address,
      amount: @amount,
      memo: attempt_memo
    )
    redirect_to_receipt(:confirmed, recipient: recipient, amount: @amount, signature: transfer.signature)
  rescue Sdp::Timeout
    reconcile_after_timeout(recipient, amount, attempt_memo)
  rescue Sdp::TransactionFailed => e
    render_form_again(error: "The transfer failed on-chain — no money moved. (#{e.message}) You can try again.")
  rescue Sdp::Unavailable
    render_form_again(error: "We couldn't reach the payments service — no money moved. Try again in a moment.")
  rescue Sdp::Error => e
    # Everything else SDP raises here (rate limit, validation, auth) is a
    # pre-execution rejection — the transfer was never submitted.
    render_form_again(error: "The payments service rejected this transfer — no money moved. (#{e.message}) You can try again.")
  end

  # The create call timed out: the outcome is UNKNOWN and we must not retry
  # blindly (no idempotency key upstream). Look for our memo in the list.
  def reconcile_after_timeout(recipient, amount, attempt_memo)
    match = find_transfer_by_memo(attempt_memo)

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

  # The memo positively identifies our attempt: no recipient/amount/time
  # heuristics, so a concurrent recurring transfer or an earlier identical
  # send can never be mistaken for this one. No match (or a failed read)
  # means genuinely unknown — the user decides from the receipt page.
  def find_transfer_by_memo(attempt_memo)
    rows = Sdp.client.list_transfers(wallet: Current.user.sdp_wallet_id)
    rows.find { |row| row[:memo] == attempt_memo && %w[processing confirmed finalized].include?(row[:status]) }
  rescue Sdp::Error
    nil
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

  def parse_amount(raw)
    return nil if raw.blank?

    BigDecimal(raw.to_s)
  rescue ArgumentError
    nil
  end
end
