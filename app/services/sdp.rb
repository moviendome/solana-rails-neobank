# frozen_string_literal: true

# Explicit namespace for the SDP API integration (client + typed errors).
module Sdp
  # Memoized app-wide client built from ENV. Tests construct their own
  # clients with explicit base_url/api_key instead.
  def self.client
    @client ||= Client.new
  end

  def self.reset_client!
    @client = nil
  end
end

# Force the typed error classes to load with the namespace: Zeitwerk maps
# sdp/errors.rb to Sdp::Errors, but the file defines Sdp::Unauthorized,
# Sdp::Timeout, etc. at the Sdp level. Touching Sdp::Errors here makes every
# error constant available as soon as anything references Sdp.
Sdp::Errors
