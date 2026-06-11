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
    @entries = build_entries
  end

  # GET /activity/latest — the home screen's compact strip (lazy turbo-frame).
  def latest
    @entries = build_entries&.first(LATEST_COUNT)
    render layout: false
  end

  LATEST_COUNT = 4

  private

  def build_entries
    rows = Sdp.client.list_transfers(wallet: Current.user.sdp_wallet_id)
    users = users_by_wallet_key(rows)
    recurring = recurring_executions_by_signature
    rows.map { |row| entry_for(row, users, recurring) }
  rescue Sdp::Error
    nil # feed unavailable — render the honest empty state
  end

  def entry_for(row, users, recurring)
    Entry.new(
      label: label_for(row, users, recurring),
      direction: row[:direction],
      status: row[:status],
      amount: row[:amount],
      signature: row[:signature],
      created_at: row[:created_at]
    )
  end

  def label_for(row, users, recurring)
    if row[:direction] == "inbound"
      sender = users[row[:source]]
      sender ? "Received from #{sender.name}" : "Deposit"
    elsif (execution = row[:signature].presence && recurring[row[:signature]])
      # This outbound row was fired by a schedule, not a manual send.
      "Recurring · #{execution.recurring_payment.recipient.name}"
    else
      recipient = users[row[:destination]]
      recipient ? "Sent to #{recipient.name}" : "Sent to #{helpers.truncate_middle(row[:destination]) || 'unknown'}"
    end
  end

  # The current user's recurring executions, keyed by on-chain signature —
  # one query, simple hash lookup while labeling rows.
  def recurring_executions_by_signature
    RecurringExecution
      .joins(:recurring_payment)
      .where(recurring_payments: { user_id: Current.user.id })
      .where.not(signature: [ nil, "" ])
      .includes(recurring_payment: :recipient)
      .index_by(&:signature)
  end

  # SDP rows may carry either side as a wallet id or a public address —
  # index app users under both keys, loading only the users the fetched
  # rows actually reference (never the whole table).
  def users_by_wallet_key(rows)
    keys = rows.flat_map { |row| [ row[:source], row[:destination] ] }.compact_blank.uniq
    return {} if keys.empty?

    User.wallet_ready
        .where(sdp_wallet_id: keys).or(User.wallet_ready.where(wallet_address: keys))
        .each_with_object({}) do |user, index|
      index[user.sdp_wallet_id] = user
      index[user.wallet_address] = user
    end
  end
end
