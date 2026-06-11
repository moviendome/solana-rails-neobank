class ApplicationController < ActionController::Base
  include Authentication
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  private

  # Money screens need a provisioned custody wallet. Controllers opt in with
  # `before_action :require_ready_wallet`.
  def require_ready_wallet
    return if Current.user.wallet_ready?

    redirect_to root_path, alert: "Your wallet is still being set up — try again in a moment."
  end

  # SOL balance as a BigDecimal, or nil when unknown (Sdp::Sol returns nil on
  # unreachable SDP / missing SOL row; never read as 0). Shared by the
  # transfer and deposit flows.
  def read_sol_balance
    Sdp::Sol.read_balance(Current.user.sdp_wallet_id)
  end

  # Everyone you can pay: other users whose custody wallet is provisioned.
  # Shared by the transfer and recurring-payment forms.
  def recipients
    User.wallet_ready.where.not(id: Current.user.id).order(:name)
  end
end
