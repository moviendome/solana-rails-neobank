# frozen_string_literal: true

require "bigdecimal"

module Sdp
  # SOL/USD pricing via Jupiter (solrengine-tokens). The price is decorative
  # — an indicative line under the hero balance — so every failure path
  # degrades to nil and the UI simply omits the line. Mainnet price applied
  # to devnet balances: honest-demo rule says label it, never fake it.
  module Price
    SOL_MINT = "So11111111111111111111111111111111111111112"

    module_function

    # Live SOL/USD as BigDecimal, or nil when unpriceable. JupiterClient
    # caches per-mint for 60s in Rails.cache and returns {} on any network
    # failure; the broad rescue keeps a decorative feature from ever
    # breaking a screen.
    def sol_usd
      price = Solrengine::Tokens::JupiterClient.fetch_prices([ SOL_MINT ])[SOL_MINT]
      price ? BigDecimal(price.to_s) : nil
    rescue StandardError
      nil
    end

    # USD value of a SOL amount, or nil when either side is unknown.
    def usd_value_of(sol)
      return nil if sol.nil?

      price = sol_usd
      price && sol * price
    end
  end
end
