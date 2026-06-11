# Provisions an SDP custody wallet for a freshly signed-up user.
#
# Runs out-of-band (Solid Queue in production) so signup never blocks on the
# SDP API. Idempotent two ways:
#
#   1. The user already has a wallet persisted → do nothing.
#   2. SDP already has a wallet labeled "user-<id>" (a previous attempt's
#      create succeeded but the response was lost, e.g. a timeout) → adopt
#      it instead of creating a duplicate.
#
# The label lookup makes retrying on Sdp::Timeout safe: even if the create
# POST went through, the retry finds and adopts that wallet.
class ProvisionWalletJob < ApplicationJob
  queue_as :default

  # Transport-level failures are transient: back off and retry a few times.
  # Anything else (auth, validation) is a real bug — let it surface.
  retry_on Sdp::Unavailable, Sdp::Timeout, wait: :polynomially_longer, attempts: 5

  def perform(user)
    return if user.sdp_wallet_id.present?

    wallet = existing_wallet_for(user) || Sdp.client.create_wallet(label: label_for(user), provider: custody_provider)
    user.update!(sdp_wallet_id: wallet.id, wallet_address: wallet.public_key)
  end

  private

  def existing_wallet_for(user)
    Sdp.client.list_wallets.find { |wallet| wallet.label == label_for(user) }
  end

  def label_for(user)
    "user-#{user.id}"
  end

  # Optional override for deployments whose default custody config can't
  # create wallets (e.g. the local signer). Set SDP_CUSTODY_PROVIDER=privy.
  def custody_provider
    ENV["SDP_CUSTODY_PROVIDER"].presence
  end
end
