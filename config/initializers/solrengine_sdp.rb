# frozen_string_literal: true

# solrengine-sdp — custodial wallets via the Solana Developer Platform.
#
#   SDP_API_BASE_URL     — defaults to http://127.0.0.1:8787 (local SDP stack)
#   SDP_API_KEY          — required; Bearer key for the SDP API
#   SDP_CUSTODY_PROVIDER — optional managed-provider override (e.g. privy)
#
# A missing key fails loudly at boot (the engine's after_initialize check),
# not at the first wallet call. Tests are exempt: they stub HTTP and
# configure keys explicitly.
Solrengine::Sdp.configure do |config|
  config.api_key = ENV["SDP_API_KEY"]
  config.base_url = ENV.fetch("SDP_API_BASE_URL", "http://127.0.0.1:8787")
  config.custody_provider = ENV["SDP_CUSTODY_PROVIDER"]

  # SDP wallet labels become "lamport-user-#{id}". The pre-gem demo labeled
  # wallets "user-#{id}" — the engine always prefixes a namespace, so wallets
  # provisioned before this change won't be adopted by label and a fresh dev
  # DB provisions new ones. Acceptable on devnet; the namespace guards
  # collisions when apps share an SDP project.
  config.label_namespace = "lamport"

  # Realtime broadcast targets — what bin/solana_monitor re-fetches from SDP
  # and pushes over the wallet's Turbo Stream when its on-chain account
  # changes. The engine owns the doorbell invariants (all-or-nothing fetch,
  # retries, priority order); these lambdas own the app specifics. They run
  # in the watcher process, OUTSIDE any HTTP request — no Current.user, no
  # session — so partials get explicit locals.
  #
  # Activity first: the balance render waits on the Jupiter price fetch
  # (decorative, slow on a cold cache) and the money movement should land on
  # screen immediately regardless.
  config.broadcast_targets = [
    {
      name: :activity,
      fetch: ->(user) { ActivityFeed.entries_for(user) },
      render: ->(user, entries) {
        Turbo::StreamsChannel.broadcast_update_to(
          user.realtime_stream, target: "latest-activity",
          partial: "activity/latest", locals: { entries: entries.first(ActivityFeed::LATEST_COUNT) }
        )
        Turbo::StreamsChannel.broadcast_update_to(
          user.realtime_stream, target: "activity",
          partial: "activity/feed", locals: { entries: entries }
        )
      }
    },
    {
      name: :balance,
      # nil from Sol.read_balance means "could not read", never zero — map it
      # to :unavailable so the engine retries instead of rendering a regression.
      fetch: ->(user) { Sol.read_balance(user.sdp_wallet_id) || :unavailable },
      render: ->(user, sol) {
        Turbo::StreamsChannel.broadcast_update_to(
          user.realtime_stream, target: "balance",
          partial: "balances/balance", locals: { sol: sol, usd: Sol.usd_value_of(sol) }
        )
      }
    }
  ]
end
