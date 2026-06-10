# Provisions an SDP custody wallet for a freshly signed-up user.
#
# Runs out-of-band (Solid Queue in production) so signup never blocks on the
# SDP API. Idempotent: if the user already has a wallet, it does nothing —
# safe to retry and safe against double-enqueue.
class ProvisionWalletJob < ApplicationJob
  queue_as :default

  # Transport-level failures are transient: back off and retry a few times.
  # Anything else (auth, validation) is a real bug — let it surface.
  retry_on Sdp::Unavailable, Sdp::Timeout, wait: :polynomially_longer, attempts: 5

  def perform(user)
    return if user.sdp_wallet_id.present?

    wallet = Sdp.client.create_wallet(label: "user-#{user.id}")
    user.update!(sdp_wallet_id: wallet.id, wallet_address: wallet.public_key)
  end
end
