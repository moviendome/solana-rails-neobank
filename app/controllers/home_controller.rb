class HomeController < ApplicationController
  def show
    return unless Current.user.wallet_ready?

    @sol_balance = fetch_sol_balance
    @paused_recurring = Current.user.recurring_payments.paused.includes(:recipient)
  end

  private

  # Display string for the SOL balance, or nil when unknown — Sdp::Sol
  # returns nil on unreachable SDP / missing SOL row, and nil renders as
  # "Balance unavailable", never as 0.
  def fetch_sol_balance
    Sdp::Sol.format(Sdp::Sol.read_balance(Current.user.sdp_wallet_id))
  end
end
