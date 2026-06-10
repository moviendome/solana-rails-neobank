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
#   3. Pre-flight: amount + FEE_BUFFER must fit in the live balance, else an
#      inline error — the transfer endpoint is never called.
#   4. create_transfer is synchronous and NEVER retried. On Sdp::Timeout the
#      outcome is unknown: reconcile via list_transfers (match destination +
#      amount on a recent row) before telling the user anything, and only
#      release the lock after reconciliation completes (ensure).
class TransfersController < ApplicationController
  before_action :require_ready_wallet

  # ~5000 lamports: one signature's network fee, held back from the
  # spendable balance so the send itself can pay for its transaction.
  FEE_BUFFER = BigDecimal("0.000005")

  # How far back a listed transfer can be and still count as "ours" when
  # reconciling after a timeout.
  RECONCILE_WINDOW = 10.minutes

  def new
    load_form
    @amount = params[:amount]
    @recipient_id = params[:recipient_id]

    if params[:max].present? && @balance.present?
      max = BigDecimal(@balance.to_s) - FEE_BUFFER
      @amount = max.positive? ? max.to_s("F") : "0"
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
    unless TransferLock.acquire(Current.user)
      return redirect_to new_transfer_path,
        alert: "A transfer is already in progress — give it a few seconds to finish."
    end

    begin
      send_money(@recipient, amount)
    ensure
      # Released only after the outcome is known — including the timeout
      # reconcile, which runs inside send_money.
      TransferLock.release(Current.user)
    end
  end

  private

  def require_ready_wallet
    return if Current.user.wallet_ready?

    redirect_to root_path, alert: "Your wallet is still being set up — try again in a moment."
  end

  def send_money(recipient, amount)
    @balance = read_sol_balance

    # Pre-flight: never hand SDP a transfer that can't pay its own fee.
    if @balance.nil?
      return render_form_again(error: "We couldn't read your balance — try again in a moment.")
    elsif amount + FEE_BUFFER > BigDecimal(@balance.to_s)
      return render_form_again(
        error: "Not enough SOL — you have #{@balance} SOL and need #{(amount + FEE_BUFFER).to_s('F')} " \
               "including the network fee. Try “Send max”."
      )
    end

    @amount = amount.to_s("F")
    transfer = Sdp.client.create_transfer(
      source: Current.user.sdp_wallet_id,
      destination: recipient.wallet_address,
      amount: @amount
    )
    @signature = transfer.signature
    render :confirmed
  rescue Sdp::Timeout
    reconcile_after_timeout(recipient, amount)
  rescue Sdp::TransactionFailed => e
    render_form_again(error: "The transfer failed on-chain — no money moved. (#{e.message}) You can try again.")
  rescue Sdp::Unavailable
    render_form_again(error: "We couldn't reach the payments service — no money moved. Try again in a moment.")
  end

  # The create call timed out: the outcome is UNKNOWN and we must not retry
  # blindly (no idempotency key upstream). Look for our transfer in the list.
  def reconcile_after_timeout(recipient, amount)
    match = find_recent_matching_transfer(recipient, amount)

    case match&.dig(:status)
    when "confirmed", "finalized"
      @signature = match[:signature]
      @amount = amount.to_s("F")
      render :confirmed
    when "processing"
      @amount = amount.to_s("F")
      render :pending
    else
      @amount = amount.to_s("F")
      render :unknown
    end
  end

  def find_recent_matching_transfer(recipient, amount)
    rows = Sdp.client.list_transfers(wallet: Current.user.sdp_wallet_id)
    rows.find { |row| matches_our_send?(row, recipient, amount) }
  rescue Sdp::Error
    nil # reconcile read failed too — treat as "nothing found", user decides
  end

  def matches_our_send?(row, recipient, amount)
    return false unless %w[processing confirmed finalized].include?(row[:status])
    return false unless [ recipient.wallet_address, recipient.sdp_wallet_id ].include?(row[:destination])
    return false unless same_amount?(row[:amount], amount)

    recent?(row[:created_at])
  end

  def same_amount?(listed, amount)
    BigDecimal(listed.to_s) == amount
  rescue ArgumentError, TypeError
    false
  end

  def recent?(created_at)
    return true if created_at.blank? # no timestamp — don't exclude on it

    Time.zone.parse(created_at.to_s) >= RECONCILE_WINDOW.ago
  rescue ArgumentError
    true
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
    User.where.not(id: Current.user.id)
        .where.not(sdp_wallet_id: [ nil, "" ])
        .where.not(wallet_address: [ nil, "" ])
        .order(:name)
  end

  def parse_amount(raw)
    return nil if raw.blank?

    BigDecimal(raw.to_s)
  rescue ArgumentError
    nil
  end

  # SOL ui_amount string, or nil when unknown (SDP unreachable or the SOL
  # row missing — upstream swallows RPC failures; nil must never read as 0).
  def read_sol_balance
    balances = Sdp.client.balances(Current.user.sdp_wallet_id)
    sol = balances.find { |b| b[:token] == "SOL" }
    sol && sol[:ui_amount]
  rescue Sdp::Error
    nil
  end
end
