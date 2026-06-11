# frozen_string_literal: true

require "net/http"
require "json"
require "uri"

module Sdp
  # Zero-dependency Net::HTTP client for the SDP API.
  #
  # Success envelope:  { "data": ..., "meta": ... }
  # Error envelope:    { "error": { "code", "message" }, "meta": ... }
  #
  # Retry policy: GETs retry once on Timeout/Unavailable. POSTs NEVER retry —
  # SDP has no idempotency key, so re-sending a transfer risks a double-spend.
  class Client
    DEFAULT_BASE_URL = "http://127.0.0.1:8787"
    OPEN_TIMEOUT = 2  # seconds — fail fast when the stack isn't up
    READ_TIMEOUT = 10 # seconds — transfer confirmation is synchronous

    Wallet = Struct.new(:id, :public_key, :label, :status, keyword_init: true)
    Transfer = Struct.new(
      :id, :direction, :status, :signature, :token, :amount,
      :source, :destination, :memo, :created_at,
      keyword_init: true
    )

    attr_reader :base_url

    def initialize(base_url: ENV.fetch("SDP_API_BASE_URL", DEFAULT_BASE_URL),
                   api_key: ENV["SDP_API_KEY"],
                   open_timeout: OPEN_TIMEOUT,
                   read_timeout: READ_TIMEOUT)
      if api_key.to_s.strip.empty?
        raise ConfigurationError, "SDP_API_KEY is missing or blank. " \
          "Set it to an API key from your local SDP stack (see README)."
      end

      @base_url = base_url.to_s.chomp("/")
      @api_key = api_key
      @open_timeout = open_timeout
      @read_timeout = read_timeout
    end

    # POST /v1/wallets → Wallet(id:, public_key:, ...)
    # Wallet#id is SDP's walletId (the identifier the payments API expects).
    def create_wallet(label: nil, provider: nil)
      data = post("/v1/wallets", { label: label, provider: provider }.compact)
      wallet_struct(data[:wallet] || data)
    end

    # GET /v1/wallets → [Wallet, ...]
    # Same envelope conventions as the rest of the API: data is either the
    # array itself or { wallets: [...] }. Each entry maps walletId → Wallet#id
    # exactly like create_wallet.
    def list_wallets
      data = get("/v1/wallets")
      wallets = data.is_a?(Array) ? data : (data[:wallets] || [])
      wallets.map { |wallet| wallet_struct(wallet) }
    end

    # GET /v1/payments/wallets/:id/balances → [{token:, ui_amount:, ...}, ...]
    # Upstream swallows RPC failures, so the SOL entry may be MISSING entirely.
    # We return exactly what SDP returned — callers must treat a missing SOL
    # row as "unavailable", never as zero.
    def balances(wallet_id)
      data = get("/v1/payments/wallets/#{wallet_id}/balances")
      return data if data.is_a?(Array)

      wallet_balances = data[:wallet_balances] || data
      wallet_balances[:balances] || []
    end

    # POST /v1/payments/transfers → Transfer(id:, status:, signature:, ...)
    # Synchronous: SDP signs, sends, and confirms before responding.
    # NEVER retried (see class docs).
    def create_transfer(source:, destination:, amount:, memo: nil)
      payload = { source: source, destination: destination, token: "SOL", amount: amount.to_s }
      payload[:memo] = memo if memo
      data = post("/v1/payments/transfers", payload)
      transfer_struct(data[:transfer] || data)
    end

    # GET /v1/payments/transfers?wallet=... → [transfer_hash, ...]
    # Paginated envelope: data is the array. Hashes keep every field SDP sent
    # (snake_cased, symbolized): :id, :direction, :status, :signature,
    # :amount, :source, :destination, :created_at, :memo, ...
    def list_transfers(wallet:, **filters)
      data = get("/v1/payments/transfers", query: { wallet: wallet }.merge(filters))
      data.is_a?(Array) ? data : (data[:transfers] || [])
    end

    private

    def get(path, query: nil)
      uri = build_uri(path, query)
      with_read_retry do
        perform(Net::HTTP::Get.new(uri), uri)
      end
    end

    def post(path, payload)
      uri = build_uri(path, nil)
      request = Net::HTTP::Post.new(uri)
      request["Content-Type"] = "application/json"
      request.body = JSON.generate(payload)
      perform(request, uri) # no retry wrapper — writes are never retried
    end

    # Reads are safe to retry exactly once on transport-level failures.
    def with_read_retry
      attempts = 0
      begin
        attempts += 1
        yield
      rescue Sdp::Timeout, Sdp::Unavailable
        retry if attempts < 2
        raise
      end
    end

    def perform(request, uri)
      request["Authorization"] = "Bearer #{@api_key}"
      request["Accept"] = "application/json"

      response = Net::HTTP.start(
        uri.host, uri.port,
        use_ssl: uri.scheme == "https",
        open_timeout: @open_timeout,
        read_timeout: @read_timeout
      ) { |http| http.request(request) }

      handle(response)
    rescue Net::OpenTimeout => e
      # The TCP connection never opened — the request was definitely not
      # sent, so this is "unreachable" (safe to retry/fall back), never the
      # unknown-outcome Timeout that triggers transfer reconciliation.
      raise Sdp::Unavailable.new("SDP unreachable (connect timeout): #{e.message}", http_status: nil)
    rescue Net::ReadTimeout => e
      raise Sdp::Timeout.new("SDP request timed out: #{e.message}", http_status: nil)
    rescue Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::EHOSTUNREACH, SocketError, EOFError => e
      raise Sdp::Unavailable.new("SDP unreachable: #{e.message}", http_status: nil)
    end

    def build_uri(path, query)
      uri = URI.parse("#{@base_url}#{path}")
      if query
        compacted = query.compact
        uri.query = URI.encode_www_form(compacted) unless compacted.empty?
      end
      uri
    end

    def handle(response)
      status = response.code.to_i
      body = parse_body(response.body)

      if (200..299).cover?(status)
        return symbolize(body.is_a?(Hash) && body.key?("data") ? body["data"] : body)
      end

      raise_typed_error(status, body)
    end

    def parse_body(raw)
      return nil if raw.nil? || raw.empty?
      JSON.parse(raw)
    rescue JSON::ParserError
      nil
    end

    def raise_typed_error(status, body)
      error = body.is_a?(Hash) ? body["error"] : nil
      code = error.is_a?(Hash) ? error["code"] : nil
      message = (error.is_a?(Hash) && error["message"]) || "SDP request failed (HTTP #{status})"
      meta = body.is_a?(Hash) ? body["meta"] : nil

      klass = error_class_for(status, code)
      raise klass.new(message, code: code, http_status: status, meta: meta)
    end

    # Code takes precedence over status; status is the fallback. A 5xx that
    # doesn't carry SDP's error shape is treated as Unavailable (proxy error,
    # crash page, etc.) so GETs can retry it.
    def error_class_for(status, code)
      case code
      when "UNAUTHORIZED"               then return Sdp::Unauthorized
      when "INSUFFICIENT_PERMISSIONS"   then return Sdp::InsufficientPermissions
      when "FORBIDDEN"                  then return Sdp::Forbidden
      when "TRANSACTION_FAILED"         then return Sdp::TransactionFailed
      when "RATE_LIMITED"               then return Sdp::RateLimited
      when "NOT_FOUND"                  then return Sdp::NotFound
      when "BAD_REQUEST", "VALIDATION_ERROR" then return Sdp::BadRequest
      end

      case status
      when 401 then Sdp::Unauthorized
      when 403 then Sdp::Forbidden
      when 404 then Sdp::NotFound
      when 429 then Sdp::RateLimited
      when 400..499 then Sdp::BadRequest
      when 500..599 then Sdp::Unavailable
      else Sdp::Error
      end
    end

    def wallet_struct(hash)
      Wallet.new(
        id: hash[:wallet_id] || hash[:id],
        public_key: hash[:public_key],
        label: hash[:label],
        status: hash[:status]
      )
    end

    def transfer_struct(hash)
      Transfer.new(
        id: hash[:id],
        direction: hash[:direction],
        status: hash[:status],
        signature: hash[:signature],
        token: hash[:token],
        amount: hash[:amount],
        source: hash[:source],
        destination: hash[:destination],
        memo: hash[:memo],
        created_at: hash[:created_at]
      )
    end

    # camelCase JSON → snake_case symbol keys, recursively.
    def symbolize(value)
      case value
      when Hash  then value.each_with_object({}) { |(k, v), h| h[underscore_key(k)] = symbolize(v) }
      when Array then value.map { |v| symbolize(v) }
      else value
      end
    end

    def underscore_key(key)
      key.to_s.gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase.to_sym
    end
  end
end
