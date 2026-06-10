# frozen_string_literal: true

require "bigdecimal"

# "Add money": faucet-first devnet funding with a treasury fallback (KTD5).
#
# The deposit amount is fixed at 1 SOL for the demo. The flow:
#
#   1. Read the pre-deposit SOL balance.
#   2. requestAirdrop via the devnet faucet (one attempt, never retried).
#   3. On faucet failure, fall back to an SDP transfer from the treasury
#      wallet (ENV TREASURY_WALLET_ID) when one is configured.
#   4. On success (either path — the user sees ONE outcome), poll balances
#      briefly; claim "money added" only once the balance has increased,
#      otherwise soft-success ("balance may take a moment"). Never claim
#      failure after the funds were sent.
#
# A faucet 429 starts a 60s cooldown (session) and the deposit button renders
# disabled with countdown copy until it elapses.
class DepositsController < ApplicationController
  DEPOSIT_SOL = 1
  DEPOSIT_LAMPORTS = 1_000_000_000 # 1 SOL
  FAUCET_COOLDOWN_SECONDS = 60

  # Polling stays under ~5s total: first read is immediate, then up to four
  # more reads with a short sleep in between.
  POLL_ATTEMPTS = 5
  POLL_INTERVAL_SECONDS = 0.9

  def new
    @cooldown_remaining = faucet_cooldown_remaining
  end

  def create
    unless Current.user.wallet_ready?
      redirect_to root_path, alert: "Your wallet is still being set up — try again in a moment."
      return
    end

    pre_deposit_sol = read_sol_balance

    if fund_via_faucet || fund_via_treasury
      if balance_increased?(pre_deposit_sol)
        redirect_to root_path, notice: "Money added — #{DEPOSIT_SOL} SOL is in your account."
      else
        redirect_to root_path, notice: "Deposit sent — your balance may take a moment to update."
      end
    else
      redirect_to new_deposit_path,
        alert: "We couldn't add money right now — the devnet faucet is busy. Please try again in a minute."
    end
  end

  private

  # --- funding paths -------------------------------------------------------

  def fund_via_faucet
    signature = Sdp::Faucet.new.request_airdrop(Current.user.wallet_address, DEPOSIT_LAMPORTS)
    Rails.logger.info("[deposit] faucet airdrop for user #{Current.user.id} (sig #{signature})")
    true
  rescue Sdp::Faucet::RateLimited => e
    session[:last_faucet_429_at] = Time.current.iso8601
    Rails.logger.info("[deposit] faucet rate limited for user #{Current.user.id}: #{e.message}")
    false
  rescue Sdp::Faucet::Unavailable => e
    Rails.logger.info("[deposit] faucet unavailable for user #{Current.user.id}: #{e.message}")
    false
  end

  def fund_via_treasury
    return false if treasury_wallet_id.blank?

    transfer = Sdp.client.create_transfer(
      source: treasury_wallet_id,
      destination: Current.user.wallet_address,
      amount: DEPOSIT_SOL.to_s
    )
    Rails.logger.info("[deposit] treasury fallback for user #{Current.user.id} (sig #{transfer.signature})")
    true
  rescue Sdp::Error => e
    Rails.logger.warn("[deposit] treasury fallback failed for user #{Current.user.id}: #{e.class} #{e.message}")
    false
  end

  def treasury_wallet_id
    ENV["TREASURY_WALLET_ID"]
  end

  # --- balance polling -----------------------------------------------------

  # True once a balance read exceeds the pre-deposit amount (or any balance
  # appears when the pre-deposit read failed). False means "not visible yet",
  # never "the deposit failed" — devnet commitment lag is normal.
  def balance_increased?(pre_deposit_sol)
    POLL_ATTEMPTS.times do |attempt|
      sleep(poll_interval) if attempt.positive?
      sol = read_sol_balance
      next if sol.nil?
      return true if pre_deposit_sol.nil? || BigDecimal(sol.to_s) > BigDecimal(pre_deposit_sol.to_s)
    end
    false
  end

  # SOL ui_amount string, or nil when unknown (SDP unreachable or SOL row
  # missing — upstream swallows RPC failures).
  def read_sol_balance
    balances = Sdp.client.balances(Current.user.sdp_wallet_id)
    sol = balances.find { |b| b[:token] == "SOL" }
    sol && sol[:ui_amount]
  rescue Sdp::Error
    nil
  end

  def poll_interval
    Rails.application.config.x.deposit_poll_interval || POLL_INTERVAL_SECONDS
  end

  # --- faucet cooldown -----------------------------------------------------

  # Seconds left in the cooldown window, or nil when no cooldown applies.
  def faucet_cooldown_remaining
    last_429 = session[:last_faucet_429_at]
    return nil if last_429.blank?

    remaining = FAUCET_COOLDOWN_SECONDS - (Time.current - Time.iso8601(last_429.to_s))
    remaining.positive? ? remaining.ceil : nil
  rescue ArgumentError
    nil
  end
end
