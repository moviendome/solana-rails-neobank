# frozen_string_literal: true

module Realtime
  # Turns a chain-change signal ("this wallet's account changed") into Turbo
  # Stream updates for the wallet owner's screens — or into silence. The
  # WebSocket notification is only a doorbell: all displayed data is
  # re-fetched from SDP here, and nothing is broadcast unless every fetch
  # succeeded. Screens therefore never regress from good data to an
  # "unavailable" state mid-session; the last good content simply stays.
  class WalletBroadcaster
    def self.call(wallet_address)
      new(wallet_address).call
    end

    def initialize(wallet_address)
      @wallet_address = wallet_address
    end

    def call
      user = User.wallet_ready.find_by(wallet_address: @wallet_address)
      return unless user # fee payer, externals — not ours to broadcast

      sol = Sdp::Sol.read_balance(user.sdp_wallet_id)
      return if sol.nil? # SDP unreachable or balance unknown — keep last good content

      entries = ActivityFeed.entries_for(user)
      broadcast(user, sol, entries)
    rescue Sdp::Error => e
      Rails.logger.warn("[Realtime] Skipping broadcast for #{@wallet_address}: #{e.class}")
    end

    private

    def broadcast(user, sol, entries)
      stream = user.realtime_stream

      Turbo::StreamsChannel.broadcast_update_to(
        stream, target: "balance",
        partial: "balances/balance", locals: { sol: sol, usd: Sdp::Price.usd_value_of(sol) }
      )
      Turbo::StreamsChannel.broadcast_update_to(
        stream, target: "latest-activity",
        partial: "activity/latest", locals: { entries: entries.first(ActivityFeed::LATEST_COUNT) }
      )
      Turbo::StreamsChannel.broadcast_update_to(
        stream, target: "activity",
        partial: "activity/feed", locals: { entries: entries }
      )
    end
  end
end
