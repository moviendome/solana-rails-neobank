# frozen_string_literal: true

require "json"

# Core of bin/demo-setup: idempotent demo seeding for the 3-minute recording.
#
#   1. Demo users Ana + Leo (password "demo-password") with wallets
#      provisioned synchronously — re-running never duplicates anything.
#   2. A treasury wallet (the faucet fallback for on-camera deposits),
#      persisted to .demo-treasury (gitignored) so re-runs reuse it.
#   3. Treasury funding via the devnet faucet with retries + backoff —
#      faucet 429s are fine at setup time, fatal on camera.
#
# Extracted from the bin/ wrapper so the idempotency contract is unit-testable
# (WebMock stubs for SDP + faucet; no real network, no real sleeps).
class DemoSetup
  DEMO_PASSWORD = "demo-password"
  DEMO_USERS = [
    { name: "Ana", email_address: "ana@demo.bank" },
    { name: "Leo", email_address: "leo@demo.bank" }
  ].freeze

  TREASURY_LABEL = "treasury"
  TREASURY_FUND_LAMPORTS = 5_000_000_000 # 5 SOL per airdrop request
  TREASURY_TARGET_SOL = BigDecimal("2")  # already-funded threshold — skip the faucet
  FAUCET_ATTEMPTS = 5
  FAUCET_BACKOFF_BASE = 2 # seconds: 2, 4, 8, 16 between attempts

  def initialize(out: $stdout,
                 treasury_path: Rails.root.join(".demo-treasury"),
                 faucet: nil,
                 sleeper: ->(seconds) { sleep(seconds) })
    @out = out
    @treasury_path = Pathname(treasury_path)
    @faucet = faucet || Solrengine::Sdp::Faucet.new
    @sleeper = sleeper
  end

  # Returns the treasury wallet id (also printed as an export line).
  def call
    say "== Lamport demo setup =="

    users = DEMO_USERS.map { |attrs| ensure_user(**attrs) }
    treasury = ensure_treasury
    fund_treasury(treasury)

    say ""
    say "Demo users (password: #{DEMO_PASSWORD.inspect}):"
    users.each { |user| say "  #{user.email_address}  wallet=#{user.sdp_wallet_id}" }
    say "Treasury wallet: #{treasury[:wallet_id]} (#{treasury[:public_key]})"
    say ""
    say "Add this to the environment that runs the app:"
    say ""
    say "  export TREASURY_WALLET_ID=#{treasury[:wallet_id]}"
    say ""

    treasury[:wallet_id]
  end

  private

  attr_reader :out, :treasury_path, :faucet, :sleeper

  def say(message)
    out.puts(message)
  end

  # -- demo users -------------------------------------------------------------

  def ensure_user(name:, email_address:)
    user = User.find_by(email_address: email_address)
    if user
      say "User #{email_address} already exists — leaving it alone."
    else
      user = User.create!(name: name, email_address: email_address,
                          password: DEMO_PASSWORD, password_confirmation: DEMO_PASSWORD)
      say "Created user #{email_address}."
    end

    ensure_wallet(user)
    user.reload
  end

  # Synchronous provisioning: the demo can't wait on a queue worker that may
  # not be running yet. The engine's ProvisionWalletJob is idempotent (skips
  # ready rows, adopts labeled wallets), so calling it here never
  # double-provisions.
  #
  # The job swallows transient SDP failures by scheduling a retry (which
  # nothing here would run), so verify the wallet actually landed — a demo
  # "succeeding" with wallet-less users is worse than failing loudly.
  def ensure_wallet(user)
    if user.wallet_ready?
      say "  wallet already provisioned (#{user.sdp_wallet_id})."
      return
    end

    Solrengine::Sdp::ProvisionWalletJob.perform_now(user)

    if user.reload.sdp_wallet_id.blank?
      say "  ERROR: wallet provisioning for #{user.email_address} did not complete —"
      say "  is the SDP stack running and reachable? Aborting demo setup."
      raise "Demo setup aborted: #{user.email_address} has no SDP wallet"
    end

    say "  wallet provisioned (#{user.sdp_wallet_id})."
  end

  # -- treasury ---------------------------------------------------------------

  # The treasury id/address live in .demo-treasury (gitignored) so re-runs —
  # and the app via TREASURY_WALLET_ID — keep using the same funded wallet.
  def ensure_treasury
    if (existing = read_treasury_file)
      say "Treasury wallet already exists (#{existing[:wallet_id]}) — reusing it."
      return existing
    end

    wallet = Solrengine::Sdp.client.create_wallet(label: TREASURY_LABEL)
    treasury = { wallet_id: wallet.id, public_key: wallet.public_key }
    treasury_path.write(JSON.pretty_generate(treasury))
    say "Created treasury wallet #{wallet.id} (saved to #{treasury_path.basename})."
    treasury
  end

  def read_treasury_file
    return nil unless treasury_path.exist?

    data = JSON.parse(treasury_path.read, symbolize_names: true)
    return nil if data[:wallet_id].blank? || data[:public_key].blank?

    data.slice(:wallet_id, :public_key)
  rescue JSON::ParserError
    nil
  end

  # -- funding ----------------------------------------------------------------

  def fund_treasury(treasury)
    balance = Sol.read_balance(treasury[:wallet_id])
    if balance && balance >= TREASURY_TARGET_SOL
      say "Treasury already funded (#{Sol.format(balance)} SOL) — skipping the faucet."
      return
    end

    say "Funding treasury via devnet faucet (up to #{FAUCET_ATTEMPTS} attempts)…"
    FAUCET_ATTEMPTS.times do |attempt|
      signature = faucet.request_airdrop(treasury[:public_key], TREASURY_FUND_LAMPORTS)
      say "  airdrop landed (sig #{signature})."
      return
    rescue Solrengine::Sdp::Faucet::Error => e
      say "  attempt #{attempt + 1}/#{FAUCET_ATTEMPTS} failed: #{e.message}"
      sleeper.call(FAUCET_BACKOFF_BASE * (2**attempt)) if attempt < FAUCET_ATTEMPTS - 1
    end

    say "  WARNING: the faucet never paid out. Re-run bin/demo-setup in a few"
    say "  minutes, or fund #{treasury[:public_key]} manually (any devnet faucet)."
  end
end
