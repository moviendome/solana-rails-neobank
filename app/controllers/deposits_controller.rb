# frozen_string_literal: true

require "bigdecimal"

# "Add money": faucet-first devnet funding with a treasury fallback (KTD5).
#
# The deposit amount is fixed at 0.1 SOL for the demo (devnet faucets
# reliably grant small amounts; 1 SOL requests are frequently rejected). The flow:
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
  before_action :require_ready_wallet

  DEPOSIT_SOL = BigDecimal("0.1")
  DEPOSIT_LAMPORTS = 100_000_000 # 0.1 SOL
  FAUCET_COOLDOWN_SECONDS = 60

  # Polling stays bounded: balance reads run through a short-timeout client
  # (POLL_TIMEOUT) so a degraded SDP can't pin this Puma thread for the full
  # default read timeout per attempt. Tests set poll_interval to 0 so
  # polling scenarios never sleep.
  POLL_ATTEMPTS = 3
  POLL_TIMEOUT = 2 # seconds, open and read
  cattr_accessor :poll_interval, default: 0.9

  def new
    @cooldown_remaining = faucet_cooldown_remaining
  end

  def create
    # The cooldown is enforced here, not just on the disabled button — a
    # direct POST during cooldown must not fall through to the treasury
    # (that path would silently drain it once the faucet rate-limits).
    if faucet_cooldown_remaining
      return redirect_to new_deposit_path,
        alert: "The faucet needs a short break — try again in a few seconds."
    end

    pre_deposit_sol = quick_read_sol_balance

    outcome = fund_via_faucet
    outcome = fund_via_treasury if outcome == :failed

    case outcome
    when :sent
      if balance_increased?(pre_deposit_sol)
        redirect_to root_path, notice: "Money added — #{Sol.format(DEPOSIT_SOL)} SOL is in your account."
      else
        redirect_to root_path, notice: "Deposit sent — your balance may take a moment to update."
      end
    when :unknown
      # A funding request timed out: the money may still arrive. Never claim
      # failure, never double-fund — soft outcome without the polling claim.
      redirect_to root_path, notice: "Deposit sent — your balance may take a moment to update."
    else
      redirect_to new_deposit_path,
        alert: "We couldn't add money right now — the devnet faucet is busy. Please try again in a minute."
    end
  end

  private

  # --- funding paths -------------------------------------------------------

  # :sent — the airdrop definitely went out.
  # :unknown — the request timed out; the airdrop may land late. Do NOT fall
  #            through to the treasury (that would risk double-funding).
  # :failed — the airdrop definitely did not happen; the fallback may run.
  def fund_via_faucet
    signature = Solrengine::Sdp::Faucet.new.request_airdrop(Current.user.wallet_address, DEPOSIT_LAMPORTS)
    Rails.logger.info("[deposit] faucet airdrop for user #{Current.user.id} (sig #{signature})")
    :sent
  rescue Solrengine::Sdp::Faucet::RateLimited => e
    session[:last_faucet_429_at] = Time.current.iso8601
    Rails.logger.info("[deposit] faucet rate limited for user #{Current.user.id}: #{e.message}")
    :failed
  rescue Solrengine::Sdp::Faucet::TimedOut => e
    Rails.logger.info("[deposit] faucet timed out for user #{Current.user.id} — airdrop may land late: #{e.message}")
    :unknown
  rescue Solrengine::Sdp::Faucet::Unavailable => e
    Rails.logger.info("[deposit] faucet unavailable for user #{Current.user.id}: #{e.message}")
    :failed
  end

  # Same outcome semantics as fund_via_faucet: a Timeout means the treasury
  # transfer may have gone through — soft outcome, never failure copy.
  def fund_via_treasury
    return :failed if treasury_wallet_id.blank?

    transfer = Solrengine::Sdp.client.create_transfer(
      source: treasury_wallet_id,
      destination: Current.user.wallet_address,
      amount: Sol.format(DEPOSIT_SOL)
    )
    Rails.logger.info("[deposit] treasury fallback for user #{Current.user.id} (sig #{transfer.signature})")
    :sent
  rescue Sdp::Timeout => e
    Rails.logger.warn("[deposit] treasury fallback timed out for user #{Current.user.id} — funds may have moved: #{e.message}")
    :unknown
  rescue Sdp::Error => e
    Rails.logger.warn("[deposit] treasury fallback failed for user #{Current.user.id}: #{e.class} #{e.message}")
    :failed
  end

  def treasury_wallet_id
    ENV["TREASURY_WALLET_ID"]
  end

  # --- balance polling -----------------------------------------------------

  # True once a balance read exceeds the pre-deposit amount (or any balance
  # appears when the pre-deposit read failed). False means "not visible yet",
  # never "the deposit failed" — devnet commitment lag is normal, and the
  # realtime broadcaster delivers the update once the chain confirms.
  def balance_increased?(pre_deposit_sol)
    POLL_ATTEMPTS.times do |attempt|
      sleep(poll_interval) if attempt.positive?
      sol = quick_read_sol_balance
      next if sol.nil?
      return true if pre_deposit_sol.nil? || sol > pre_deposit_sol
    end
    false
  end

  # Balance read with short timeouts: in-request polling must stay snappy
  # even when SDP is degraded (the default client would block ~24s per read).
  def quick_read_sol_balance
    Sol.read_balance(Current.user.sdp_wallet_id, client: quick_client)
  end

  def quick_client
    @quick_client ||= Sdp::Client.new(
      api_key: Solrengine::Sdp.configuration.api_key,
      base_url: Solrengine::Sdp.configuration.base_url,
      open_timeout: POLL_TIMEOUT,
      read_timeout: POLL_TIMEOUT
    )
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
