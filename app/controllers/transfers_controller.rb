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
#   3. Pre-flight: amount + Sol.fee_buffer must fit in the live balance, else
#      an inline error — the transfer endpoint is never called.
#   4. Solrengine::Sdp::Transfer.execute! persists the attempt BEFORE the
#      POST and never retries it (no idempotency key upstream). On a read
#      timeout the row lands in "unknown" and the engine's TrackTransferJob
#      reconciles it by memo token out-of-band — the receipt renders honestly
#      from whatever state the row is in.
class TransfersController < ApplicationController
  before_action :require_ready_wallet

  def new
    load_form
    @amount = params[:amount]
    @recipient_id = params[:recipient_id]

    if params[:max].present? && @balance.present?
      max = @balance - Sol.fee_buffer
      @amount = max.positive? ? Sol.format(max) : "0"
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
      # Released once the POST outcome is on the row. An "unknown" row's
      # reconciliation continues in TrackTransferJob — the lock doesn't wait
      # on it; the engine's memo token guarantees positive identification.
      TransferLock.release(Current.user, lock_token)
    end
  end

  # GET /transfers/receipt — renders the outcome from the persisted engine
  # row stashed by redirect_to_receipt. Refreshing or revisiting without a
  # fresh receipt returns to the form.
  def receipt
    transfer = Solrengine::Sdp::Transfer.find_by(id: flash[:transfer_receipt])
    return redirect_to new_transfer_path if transfer.nil?

    @recipient = User.wallet_ready.find_by(wallet_address: transfer.destination)
    return redirect_to new_transfer_path if @recipient.nil?

    @amount = transfer.amount
    @signature = transfer.signature
    case transfer.status
    when "confirmed", "finalized" then render :confirmed
    when "processing" then render :pending
    else render :unknown
    end
  end

  private

  def send_money(recipient, amount)
    @balance = read_sol_balance

    # Pre-flight with the demo's copy: never hand SDP a transfer that can't
    # pay its own fee, and treat an unreadable balance as "try again" (the
    # engine's preflight deliberately lets nil through — the POST is the
    # authority — but this flow prefers the soft error).
    if @balance.nil?
      return render_form_again(error: "We couldn't read your balance — try again in a moment.")
    elsif amount + Sol.fee_buffer > @balance
      return render_form_again(
        error: "Not enough SOL — you have #{Sol.format(@balance)} SOL and need " \
               "#{Sol.format(amount + Sol.fee_buffer)} including the network fee. Try “Send max”."
      )
    end

    @amount = Sol.format(amount)
    transfer = Solrengine::Sdp::Transfer.execute!(
      source: Current.user.sdp_wallet_id,
      destination: recipient.wallet_address,
      amount: @amount
    )

    if transfer.failed?
      render_form_again(error: failure_message(transfer))
    else
      redirect_to_receipt(transfer)
    end
  rescue Solrengine::Sdp::InsufficientBalance
    # The engine's own preflight tripped (balance moved between our read and
    # the execute! read) — same inline error, no row was created.
    render_form_again(
      error: "Not enough SOL — you have #{Sol.format(@balance)} SOL and need " \
             "#{Sol.format(amount + Sol.fee_buffer)} including the network fee. Try “Send max”."
    )
  end

  # The engine settles every pre-receipt failure on the row; sdp_error is
  # renderable. "unsent:" marks transport failures where the request never
  # reached SDP — no money moved, distinct copy.
  def failure_message(transfer)
    reason = transfer.sdp_error.to_s
    if reason.start_with?("unsent:")
      "We couldn't reach the payments service — no money moved. Try again in a moment."
    else
      "The transfer didn't go through — no money moved. (#{reason}) You can try again."
    end
  end

  # Turbo requires form submissions to answer with a redirect — rendering the
  # outcome page directly leaves the browser sitting on the form. PRG: stash
  # the persisted row's id in flash, redirect, render it from the GET.
  def redirect_to_receipt(transfer)
    flash[:transfer_receipt] = transfer.id
    redirect_to receipt_transfers_path, status: :see_other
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
