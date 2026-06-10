class HomeController < ApplicationController
  def show
    return unless Current.user.wallet_ready?

    @sol_balance = fetch_sol_balance
  end

  private

  # Returns the SOL ui_amount string, or nil when the balance is unknown —
  # either SDP is unreachable or the SOL row is missing (SDP swallows upstream
  # RPC failures). nil renders as "Balance unavailable", never as 0.
  def fetch_sol_balance
    balances = Sdp.client.balances(Current.user.sdp_wallet_id)
    sol = balances.find { |b| b[:token] == "SOL" }
    sol && sol[:ui_amount]
  rescue Sdp::Unavailable, Sdp::Timeout
    nil
  end
end
