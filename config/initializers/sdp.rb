# frozen_string_literal: true

# SDP API configuration.
#
#   SDP_API_BASE_URL — defaults to http://127.0.0.1:8787 (local SDP stack)
#   SDP_API_KEY      — required; Bearer key for the SDP API
#
# A missing key must fail loudly at boot, not at the first wallet call.
# Tests are exempt: they stub HTTP and construct clients with explicit keys.
Rails.application.config.after_initialize do
  next if Rails.env.test?

  if ENV["SDP_API_KEY"].to_s.strip.empty?
    raise Sdp::ConfigurationError,
      "SDP_API_KEY is not set. The app cannot talk to the SDP API without it. " \
      "Start the local SDP stack and export the seeded key, e.g. " \
      "`export SDP_API_KEY=...` (see README). " \
      "Optionally set SDP_API_BASE_URL (default: #{Sdp::Client::DEFAULT_BASE_URL})."
  end
end
