# frozen_string_literal: true

module Sdp
  # Zeitwerk marker: this file maps to Sdp::Errors. The error classes below
  # are intentionally defined at the Sdp level (Sdp::Timeout, not
  # Sdp::Errors::Timeout); app/services/sdp.rb loads this file alongside the
  # namespace so they are always available.
  module Errors; end

  # Base class for every error raised by Sdp::Client.
  #
  # SDP's uniform error shape is:
  #   { "error": { "code": "...", "message": "..." }, "meta": { ... } }
  #
  # The upstream message is preserved as the exception message; the upstream
  # code and HTTP status ride along for logging/branching.
  class Error < StandardError
    attr_reader :code, :http_status, :meta

    def initialize(message = nil, code: nil, http_status: nil, meta: nil)
      super(message)
      @code = code
      @http_status = http_status
      @meta = meta
    end
  end

  # Raised at construction/boot when SDP_API_KEY (or base URL) is unusable.
  class ConfigurationError < Error; end

  # 400 / BAD_REQUEST / VALIDATION_ERROR — the request itself is wrong.
  class BadRequest < Error; end

  # 401 / UNAUTHORIZED — key missing, malformed, or revoked.
  class Unauthorized < Error; end

  # 403 / FORBIDDEN — authenticated but not allowed.
  class Forbidden < Error; end

  # 403 / INSUFFICIENT_PERMISSIONS — key lacks the required scope.
  class InsufficientPermissions < Forbidden; end

  # 404 / NOT_FOUND — wallet or transfer does not exist.
  class NotFound < Error; end

  # TRANSACTION_FAILED — the on-chain transaction was attempted and failed
  # (e.g. insufficient lamports). Never blindly retried: outcome semantics
  # differ from transport errors.
  class TransactionFailed < Error; end

  # 429 / RATE_LIMITED.
  class RateLimited < Error; end

  # Net::OpenTimeout / Net::ReadTimeout. For POSTs the outcome is UNKNOWN —
  # callers must reconcile via list_transfers before re-submitting (no
  # idempotency key upstream; retrying a transfer risks a double-spend).
  class Timeout < Error; end

  # Connection refused/reset, or a 5xx without SDP's error shape.
  class Unavailable < Error; end
end
