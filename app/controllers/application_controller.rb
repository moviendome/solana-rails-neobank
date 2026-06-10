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
end
