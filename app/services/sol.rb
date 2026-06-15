# frozen_string_literal: true

require "bigdecimal"

# App-side SOL money helpers on top of the gems: how this app reads a SOL
# balance (nil means UNKNOWN, never zero), how it formats amounts, and the
# decorative USD line. Used by the home screen, deposits, transfers, the
# recurring tick, and the realtime broadcast targets.
module Sol
  SOL_MINT = "So11111111111111111111111111111111111111112"

  # ~5000 lamports: one signature's network fee, held back from the spendable
  # balance so a send can pay for its own transaction (same constant the
  # engine's transfer preflight uses).
  FEE_BUFFER = Solrengine::Sdp::Transfer::FEE_BUFFER

  module_function

  def fee_buffer
    FEE_BUFFER
  end

  # The wallet's SOL balance as a BigDecimal, or nil when unknown — SDP
  # unreachable, or the SOL row missing entirely (upstream swallows RPC
  # fetch failures). nil must never be treated as zero.
  # Pass a custom client for non-default timeouts (deposit quick-polls).
  def read_balance(wallet_id, client: Solrengine::Sdp.client)
    sol = client.wallet_balances(wallet_id).find { |balance| balance.token == "SOL" }
    return nil if sol.nil? || sol.ui_amount.nil?

    BigDecimal(sol.ui_amount.to_s)
  rescue Sdp::Error, ArgumentError, TypeError
    nil
  end

  # Plain decimal string for display ("1.5", never "0.15e1"). nil-safe.
  def format(amount)
    amount&.to_s("F")
  end

  # USD value of a SOL amount, or nil when either side is unknown. Pricing is
  # decorative (mainnet price against devnet balances — labeled indicative in
  # the UI) and must never break a screen: the engine's price_for degrades to
  # nil on every failure path.
  def usd_value_of(sol)
    return nil if sol.nil?

    price = Solrengine::Sdp.price_for(SOL_MINT)
    price && sol * BigDecimal(price.to_s)
  end
end
