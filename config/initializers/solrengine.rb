# Solrengine gems power the realtime doorbell (accountSubscribe WebSocket in
# bin/solana_monitor) and SOL/USD pricing (Jupiter). They never replace the
# SDP API as the data source — see the broadcast targets in
# config/initializers/solrengine_sdp.rb.
Solrengine::Rpc.configure do |config|
  config.network = "devnet"
  # Public devnet WS works keyless; set SOLANA_WS_URL to a Helius wss:// URL
  # for a sturdier connection during demos.
  config.ws_url = ENV["SOLANA_WS_URL"] if ENV["SOLANA_WS_URL"].present?
end
