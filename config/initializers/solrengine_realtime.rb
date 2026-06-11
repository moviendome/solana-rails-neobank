# bin/solana_monitor fires this callback (debounced ~3s by AccountMonitor)
# whenever a watched wallet's on-chain account changes. The web process loads
# this too, harmlessly — only the monitor process ever invokes it.
Solrengine::Realtime.on_account_change = ->(wallet_address) {
  Realtime::WalletBroadcaster.call(wallet_address)
}
