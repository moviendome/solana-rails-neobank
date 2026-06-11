class BalancesController < ApplicationController
  before_action :require_ready_wallet

  # Renders the balance turbo-frame: loaded once per page visit, then kept
  # live by Realtime::WalletBroadcaster over the wallet's Turbo Stream.
  def show
    @sol_balance = Sdp::Sol.read_balance(Current.user.sdp_wallet_id)
    @usd_value = Sdp::Price.usd_value_of(@sol_balance)
  rescue Sdp::Error
    @sol_balance = nil
    @usd_value = nil
  ensure
    render layout: false
  end
end
