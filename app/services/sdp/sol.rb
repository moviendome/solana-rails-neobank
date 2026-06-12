# frozen_string_literal: true

require "bigdecimal"

module Sdp
  # Shared SOL money helpers — the one place that knows how to read a
  # wallet's SOL balance from SDP and how big the network-fee buffer is.
  # Used by the home screen, deposits, transfers, and the recurring tick.
  module Sol
    # ~5000 lamports: one signature's network fee, held back from the
    # spendable balance so a send can pay for its own transaction.
    FEE_BUFFER = BigDecimal("0.000005")

    module_function

    def fee_buffer
      FEE_BUFFER
    end

    # The wallet's SOL balance as a BigDecimal, or nil when unknown —
    # SDP unreachable, or the SOL row missing entirely (upstream swallows
    # RPC fetch failures). nil must never be treated as zero.
    # Pass a custom client for non-default timeouts (deposit quick-polls).
    def read_balance(wallet_id, client: Sdp.client)
      balances = client.balances(wallet_id)
      sol = balances.find { |b| b[:token] == "SOL" }
      return nil if sol.nil? || sol[:ui_amount].nil?

      BigDecimal(sol[:ui_amount].to_s)
    rescue Sdp::Error, ArgumentError, TypeError
      nil
    end

    # Plain decimal string for display ("1.5", never "0.15e1"). nil-safe.
    def format(amount)
      amount&.to_s("F")
    end
  end
end
