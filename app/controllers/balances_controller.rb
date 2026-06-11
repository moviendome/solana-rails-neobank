class BalancesController < ApplicationController
  before_action :require_ready_wallet

  # Renders the balance turbo-frame. The home page embeds it with a src and a
  # Stimulus poller, so balance changes (deposits, incoming transfers, external
  # sends to the address) appear without a manual reload.
  def show
    @sol_balance = Sdp::Sol.read_balance(Current.user.sdp_wallet_id)
  rescue Sdp::Error
    @sol_balance = nil
  ensure
    render layout: false
  end
end
