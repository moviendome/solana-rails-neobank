# frozen_string_literal: true

require "test_helper"
require "webmock/minitest"
require "stringio"
require "tmpdir"

class DemoSetupTest < ActiveSupport::TestCase
  SDP_URL = ENV.fetch("SDP_API_BASE_URL")    # pinned in test_helper
  FAUCET_URL = ENV.fetch("SOLANA_RPC_URL")   # pinned in test_helper
  DEMO_EMAILS = %w[ana@demo.bank leo@demo.bank].freeze

  setup do
    @dir = Dir.mktmpdir
    @treasury_path = File.join(@dir, ".demo-treasury")
    @out = StringIO.new
    @sleeps = []
  end

  teardown do
    FileUtils.remove_entry(@dir)
    WebMock.reset!
  end

  test "first run creates Ana + Leo with wallets, a treasury, and funds it" do
    stub_wallet_creation
    stub_treasury_balance("0")
    faucet = stub_faucet_success

    treasury_id = build_setup.call

    assert_equal "wal_demo_3", treasury_id # third wallet created = treasury
    DEMO_EMAILS.each do |email|
      user = User.find_by!(email_address: email)
      assert user.wallet_ready?, "#{email} should have a provisioned wallet"
      assert user.authenticate("demo-password")
    end
    assert_requested :post, "#{SDP_URL}/v1/wallets", times: 3
    assert_requested faucet
    assert File.exist?(@treasury_path), "treasury file should be persisted"
    assert_match "export TREASURY_WALLET_ID=wal_demo_3", @out.string
  end

  test "running twice duplicates nothing — no extra users, wallets, or funding" do
    stub_wallet_creation
    stub_treasury_balance("0", "5") # unfunded on run 1, funded on run 2
    stub_faucet_success

    build_setup.call
    users_after_first = User.where(email_address: DEMO_EMAILS).pluck(:id, :sdp_wallet_id).sort

    second_id = build_setup.call

    assert_equal users_after_first,
                 User.where(email_address: DEMO_EMAILS).pluck(:id, :sdp_wallet_id).sort
    assert_equal "wal_demo_3", second_id # same treasury, read back from the file
    assert_requested :post, "#{SDP_URL}/v1/wallets", times: 3 # run 2 created none
    assert_requested :post, FAUCET_URL, times: 1              # run 2 skipped the faucet
  end

  test "faucet rate limits are retried with backoff and never fail the setup" do
    stub_wallet_creation
    stub_treasury_balance("0")
    stub_request(:post, FAUCET_URL).to_return(
      { status: 429 },
      { status: 429 },
      { status: 200, body: { jsonrpc: "2.0", id: 1, result: "5sigAirdrop" }.to_json }
    )

    build_setup.call

    assert_requested :post, FAUCET_URL, times: 3
    assert_equal [ 2, 4 ], @sleeps # exponential backoff between attempts
    assert_match "airdrop landed", @out.string
  end

  test "aborts loudly when wallet provisioning leaves a user wallet-less" do
    # SDP down: the job schedules a retry (which nothing here runs) and the
    # user stays wallet-less — the setup must fail, not pretend to succeed.
    stub_request(:get, "#{SDP_URL}/v1/wallets").to_raise(Errno::ECONNREFUSED)
    stub_request(:post, "#{SDP_URL}/v1/wallets").to_raise(Errno::ECONNREFUSED)

    error = assert_raises(RuntimeError) { build_setup.call }

    assert_match(/no SDP wallet/, error.message)
    assert_match(/ERROR: wallet provisioning/, @out.string)
    assert_match(/Aborting demo setup/, @out.string)
  end

  test "a faucet that never pays out warns but still completes the setup" do
    stub_wallet_creation
    stub_treasury_balance("0")
    stub_request(:post, FAUCET_URL).to_return(status: 429)

    treasury_id = build_setup.call

    assert_equal "wal_demo_3", treasury_id
    assert_requested :post, FAUCET_URL, times: DemoSetup::FAUCET_ATTEMPTS
    assert_match(/WARNING: the faucet never paid out/, @out.string)
  end

  private

  def build_setup
    DemoSetup.new(
      out: @out,
      treasury_path: @treasury_path,
      sleeper: ->(seconds) { @sleeps << seconds }
    )
  end

  # Each created wallet gets a distinct id: wal_demo_1, wal_demo_2, …
  # ProvisionWalletJob first checks SDP for an existing labeled wallet, so
  # the list endpoint is stubbed empty alongside the create.
  def stub_wallet_creation
    stub_request(:get, "#{SDP_URL}/v1/wallets").to_return(
      status: 200,
      headers: { "Content-Type" => "application/json" },
      body: { data: { wallets: [] }, meta: {} }.to_json
    )
    counter = 0
    stub_request(:post, "#{SDP_URL}/v1/wallets").to_return do |_request|
      counter += 1
      {
        status: 201,
        headers: { "Content-Type" => "application/json" },
        body: {
          data: {
            wallet: {
              walletId: "wal_demo_#{counter}",
              publicKey: "PubKeyDemo#{counter}Base58",
              label: "demo",
              status: "active"
            }
          }
        }.to_json
      }
    end
  end

  # One response per expected balance read (treasury funding check per run).
  def stub_treasury_balance(*ui_amounts)
    responses = ui_amounts.map do |ui_amount|
      {
        status: 200,
        headers: { "Content-Type" => "application/json" },
        body: {
          data: {
            walletBalances: {
              balances: [ { token: "SOL", mint: "So111", amount: "0", uiAmount: ui_amount, decimals: 9 } ]
            }
          }
        }.to_json
      }
    end
    stub_request(:get, %r{#{SDP_URL}/v1/payments/wallets/.+/balances}).to_return(*responses)
  end

  def stub_faucet_success
    stub_request(:post, FAUCET_URL)
      .with(body: hash_including("method" => "requestAirdrop"))
      .to_return(status: 200, body: { jsonrpc: "2.0", id: 1, result: "5sigAirdrop" }.to_json)
  end
end
