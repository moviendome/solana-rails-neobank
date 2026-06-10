# frozen_string_literal: true

# Activity feed: SDP's transfer list for the current user's wallet, rendered
# verbatim (R5). SDP merges DB rows with the observed on-chain history, so
# airdrops and outside deposits surface as inbound rows with no app-side
# record — an inbound row whose source isn't an app user renders as
# "Deposit", inbound from an app user as "Received from <name>".
class ActivityController < ApplicationController
  before_action :require_ready_wallet

  Entry = Struct.new(:label, :direction, :status, :amount, :signature, :created_at, keyword_init: true)

  def index
    rows = Sdp.client.list_transfers(wallet: Current.user.sdp_wallet_id)
    users = users_by_wallet_key
    @entries = rows.map { |row| entry_for(row, users) }
  rescue Sdp::Error
    @entries = nil # feed unavailable — render the honest empty state
  end

  private

  def require_ready_wallet
    return if Current.user.wallet_ready?

    redirect_to root_path, alert: "Your wallet is still being set up — try again in a moment."
  end

  def entry_for(row, users)
    Entry.new(
      label: label_for(row, users),
      direction: row[:direction],
      status: row[:status],
      amount: row[:amount],
      signature: row[:signature],
      created_at: row[:created_at]
    )
  end

  def label_for(row, users)
    if row[:direction] == "inbound"
      sender = users[row[:source]]
      sender ? "Received from #{sender.name}" : "Deposit"
    else
      recipient = users[row[:destination]]
      recipient ? "Sent to #{recipient.name}" : "Sent to #{helpers.truncate_middle(row[:destination]) || 'unknown'}"
    end
  end

  # SDP rows may carry either side as a wallet id or a public address —
  # index app users under both keys.
  def users_by_wallet_key
    User.where.not(sdp_wallet_id: [ nil, "" ]).each_with_object({}) do |user, index|
      index[user.sdp_wallet_id] = user
      index[user.wallet_address] = user if user.wallet_address.present?
    end
  end
end
