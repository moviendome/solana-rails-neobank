# frozen_string_literal: true

module Realtime
  # Turns a chain-change signal ("this wallet's account changed") into Turbo
  # Stream updates for the wallet owner's screens — or into silence. The
  # WebSocket notification is only a doorbell: all displayed data is
  # re-fetched from SDP here, and nothing is broadcast unless every fetch
  # succeeded. Screens therefore never regress from good data to an
  # "unavailable" state mid-session; the last good content simply stays.
  #
  # A consumed doorbell never rings again, so a transient SDP hiccup at the
  # wrong moment would otherwise mean a permanently missed update. We retry
  # a few times before giving up — safe to sleep here, because the gem runs
  # this callback on a dedicated per-wallet broadcast thread.
  class WalletBroadcaster
    RETRY_ATTEMPTS = 3

    # Seconds between attempts — settable so tests don't sleep
    # (same pattern as DepositsController.poll_interval).
    cattr_accessor :retry_delay, default: 2

    def self.call(wallet_address)
      new(wallet_address).call
    end

    def initialize(wallet_address)
      @wallet_address = wallet_address
    end

    def call
      user = User.wallet_ready.find_by(wallet_address: @wallet_address)
      return unless user # fee payer, externals — not ours to broadcast

      RETRY_ATTEMPTS.times do |attempt|
        return if attempt_broadcast(user)

        sleep retry_delay unless attempt == RETRY_ATTEMPTS - 1
      end
      Rails.logger.warn("[Realtime] Giving up on #{@wallet_address}: SDP unavailable — keeping last good content")
    end

    private

    # One fetch-and-broadcast attempt. True when everything was fetched and
    # broadcast; false on any transient failure (SDP unreachable, balance
    # unknown) so the caller can retry. Never broadcasts partial data.
    def attempt_broadcast(user)
      sol = Sdp::Sol.read_balance(user.sdp_wallet_id)
      return false if sol.nil?

      entries = ActivityFeed.entries_for(user)
      broadcast(user, sol, entries)
      true
    rescue Sdp::Error
      false
    end

    def broadcast(user, sol, entries)
      stream = user.realtime_stream

      # Activity first: the balance partial waits on the Jupiter price fetch
      # (decorative, up to 15s worst-case on a cold cache), and the money
      # movement should land on screen immediately regardless.
      Turbo::StreamsChannel.broadcast_update_to(
        stream, target: "latest-activity",
        partial: "activity/latest", locals: { entries: entries.first(ActivityFeed::LATEST_COUNT) }
      )
      Turbo::StreamsChannel.broadcast_update_to(
        stream, target: "activity",
        partial: "activity/feed", locals: { entries: entries }
      )
      Turbo::StreamsChannel.broadcast_update_to(
        stream, target: "balance",
        partial: "balances/balance", locals: { sol: sol, usd: Sdp::Price.usd_value_of(sol) }
      )
    end
  end
end
