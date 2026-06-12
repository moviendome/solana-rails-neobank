class User < ApplicationRecord
  # wallet_ready scope, wallet state predicates, sdp_wallet_label, and
  # provision_wallet!/retry_provisioning! come from the engine.
  include Solrengine::Sdp::WalletOwner

  has_secure_password
  has_many :sessions, dependent: :destroy
  has_many :recurring_payments, dependent: :destroy

  normalizes :email_address, with: ->(e) { e.strip.downcase }

  validates :name, presence: true
  validates :email_address, presence: true, uniqueness: true

  # Wallet provisioning is async (Solrengine::Sdp::ProvisionWalletJob) so
  # signup never blocks on the SDP API. Fires after commit so the job can
  # reliably load the user.
  after_create_commit :provision_wallet!

  # Turbo Stream name the user's screens subscribe to and the realtime
  # broadcaster publishes on — one stream per wallet (KTD5).
  def realtime_stream
    "wallet_#{wallet_address}"
  end
end
