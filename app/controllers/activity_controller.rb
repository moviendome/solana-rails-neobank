# frozen_string_literal: true

# Activity feed: SDP's transfer list for the current user's wallet, rendered
# verbatim (R5). Entry building lives in ActivityFeed so the realtime
# broadcaster can render the same feed outside a request.
class ActivityController < ApplicationController
  before_action :require_ready_wallet

  LATEST_COUNT = 4

  def index
    @entries = feed_entries
  end

  # GET /activity/latest — the home screen's compact strip (lazy turbo-frame).
  def latest
    @entries = feed_entries(limit: LATEST_COUNT)
    render layout: false
  end

  private

  def feed_entries(limit: nil)
    ActivityFeed.entries_for(Current.user, limit: limit)
  rescue Sdp::Error
    nil # feed unavailable — render the honest empty state
  end
end
