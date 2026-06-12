class HomeController < ApplicationController
  def show
    return unless Current.user.wallet_ready?

    @paused_recurring = Current.user.recurring_payments.paused.includes(:recipient)
  end
end
