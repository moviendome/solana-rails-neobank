class User < ApplicationRecord
  has_secure_password
  has_many :sessions, dependent: :destroy
  has_many :recurring_payments, dependent: :destroy

  normalizes :email_address, with: ->(e) { e.strip.downcase }

  # Users whose custody wallet is fully provisioned (id + address) — the only
  # ones who can appear as recipients or be labeled in the activity feed.
  scope :wallet_ready, -> { where.not(sdp_wallet_id: [ nil, "" ]).where.not(wallet_address: [ nil, "" ]) }

  validates :name, presence: true
  validates :email_address, presence: true, uniqueness: true

  # Wallet provisioning is async (ProvisionWalletJob) so signup never blocks
  # on the SDP API. Fires after commit so the job can reliably load the user.
  after_create_commit :enqueue_wallet_provisioning

  def wallet_ready?
    sdp_wallet_id.present? && wallet_address.present?
  end

  # Turbo Stream name the user's screens subscribe to and the realtime
  # broadcaster publishes on — one stream per wallet (KTD5).
  def realtime_stream
    "wallet_#{wallet_address}"
  end

  private

  def enqueue_wallet_provisioning
    ProvisionWalletJob.perform_later(self)
  end
end
