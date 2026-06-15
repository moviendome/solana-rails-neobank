require "test_helper"
require "webmock/minitest"

class DepositsControllerTest < ActionDispatch::IntegrationTest
  SDP_URL = ENV.fetch("SDP_API_BASE_URL")    # http://127.0.0.1:8787 (test_helper)
  FAUCET_URL = ENV.fetch("SOLANA_RPC_URL")   # http://127.0.0.1:8899 (test_helper)
  WALLET_ID = "wal_123"
  ADDRESS = "7g4PublicKeyBase58xyz"
  TREASURY = "wal_treasury"

  setup do
    @original_treasury = ENV["TREASURY_WALLET_ID"]
    ENV.delete("TREASURY_WALLET_ID")
    @original_poll_interval = DepositsController.poll_interval
    DepositsController.poll_interval = 0 # never sleep between balance polls in tests
    @user = create_user
    sign_in_as @user
  end

  teardown do
    @original_treasury ? ENV["TREASURY_WALLET_ID"] = @original_treasury : ENV.delete("TREASURY_WALLET_ID")
    DepositsController.poll_interval = @original_poll_interval
    WebMock.reset!
  end

  # -- regression: poll_interval must be sleepable ----------------------------

  # config.x auto-vivifies unset keys to a truthy OrderedOptions, so the old
  # `config.x.deposit_poll_interval || DEFAULT` returned a non-Numeric in
  # dev/prod and sleep() raised TypeError. The interval now lives on the
  # controller itself and must always be a Numeric.
  test "poll_interval is a Numeric by default" do
    assert_kind_of Numeric, @original_poll_interval
    assert_operator @original_poll_interval, :>, 0
  end

  # -- scenario 1: faucet success -------------------------------------------

  test "faucet success adds money without touching the treasury" do
    stub_faucet_success
    stub_balances_sequence("1", "2")

    post deposit_path

    assert_redirected_to root_path
    assert_equal "Money added — 0.1 SOL is in your account.", flash[:notice]
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
  end

  # -- scenario 2: faucet 429 → treasury fallback ----------------------------

  test "faucet 429 falls back to a 1 SOL treasury transfer and sets the cooldown" do
    ENV["TREASURY_WALLET_ID"] = TREASURY
    stub_faucet_429
    stub_treasury_transfer_success
    stub_balances_sequence("1", "2")

    post deposit_path

    assert_redirected_to root_path
    assert_equal "Money added — 0.1 SOL is in your account.", flash[:notice]
    assert_requested(:post, "#{SDP_URL}/v1/payments/transfers") do |req|
      body = JSON.parse(req.body)
      body["source"] == TREASURY && body["destination"] == ADDRESS &&
        body["amount"] == "0.1" && body["token"] == "SOL"
    end

    # The 429 cooldown sticks even though the treasury path succeeded.
    get new_deposit_path
    assert_match "Faucet cooling down", response.body
  end

  # -- faucet timeout: outcome unknown — never fall through to treasury -------

  test "faucet read-timeout skips the treasury and shows the soft-success copy" do
    ENV["TREASURY_WALLET_ID"] = TREASURY
    stub_request(:post, FAUCET_URL).to_raise(Net::ReadTimeout)
    stub_balances_sequence("1") # pre-deposit read only

    post deposit_path

    assert_redirected_to root_path
    assert_equal "Deposit sent — your balance may take a moment to update.", flash[:notice]
    assert_nil flash[:alert]
    # The airdrop may land late — funding twice would double-deposit.
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
  end

  # -- treasury timeout: outcome unknown — soft success, not failure ----------

  test "treasury read-timeout after a faucet 429 shows the soft-success copy, not the failure alert" do
    ENV["TREASURY_WALLET_ID"] = TREASURY
    stub_faucet_429
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_raise(Net::ReadTimeout)
    stub_balances_sequence("1")

    post deposit_path

    assert_redirected_to root_path
    assert_equal "Deposit sent — your balance may take a moment to update.", flash[:notice]
    assert_nil flash[:alert]
    assert_requested :post, "#{SDP_URL}/v1/payments/transfers", times: 1
  end

  # -- scenario 3: faucet fails, no treasury configured ----------------------

  test "faucet failure without a treasury shows an honest retry-later error" do
    stub_faucet_unavailable
    stub_balances_sequence("1") # pre-deposit read only

    post deposit_path

    assert_redirected_to new_deposit_path
    assert_match(/couldn't add money.*try again/i, flash[:alert])
    assert_nil flash[:notice]
    assert_not_requested :post, "#{SDP_URL}/v1/payments/transfers"
  end

  # -- scenario 4: treasury depleted -----------------------------------------

  test "faucet failure plus treasury TRANSACTION_FAILED shows the honest error" do
    ENV["TREASURY_WALLET_ID"] = TREASURY
    stub_faucet_429
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_return(
      status: 400,
      headers: { "Content-Type" => "application/json" },
      body: { error: { code: "TRANSACTION_FAILED", message: "insufficient lamports" }, meta: {} }.to_json
    )
    stub_balances_sequence("1")

    post deposit_path

    assert_redirected_to new_deposit_path
    assert_match(/couldn't add money.*try again/i, flash[:alert])
    assert_nil flash[:notice]
  end

  # -- scenario 5: balance polling -------------------------------------------

  test "success flash waits for the balance to increase across polls" do
    stub_faucet_success
    # pre-deposit read, then two stale polls, then the increase lands.
    stub_balances_sequence("1", "1", "1", "2")

    post deposit_path

    assert_redirected_to root_path
    assert_equal "Money added — 0.1 SOL is in your account.", flash[:notice]
  end

  test "balance never increasing yields soft success, not failure" do
    stub_faucet_success
    stub_balances_sequence("1") # repeats forever — stale on every poll

    post deposit_path

    assert_redirected_to root_path
    assert_equal "Deposit sent — your balance may take a moment to update.", flash[:notice]
    assert_nil flash[:alert]
    # pre-deposit read + 3 quick polls
    assert_requested :get, "#{SDP_URL}/v1/payments/wallets/#{WALLET_ID}/balances", times: 4
  end

  # -- faucet connect-failure: definitely unsent — fallback runs --------------

  test "faucet connect-timeout falls through to the treasury — the airdrop was never requested" do
    ENV["TREASURY_WALLET_ID"] = TREASURY
    stub_request(:post, FAUCET_URL).to_timeout # Net::OpenTimeout: never sent
    stub_treasury_transfer_success
    stub_balances_sequence("1", "2")

    post deposit_path

    assert_redirected_to root_path
    assert_equal "Money added — 0.1 SOL is in your account.", flash[:notice]
    assert_requested :post, "#{SDP_URL}/v1/payments/transfers", times: 1
  end

  # -- cooldown is enforced server-side, not just on the disabled button ------

  test "a direct POST during the faucet cooldown is refused without any funding call" do
    ENV["TREASURY_WALLET_ID"] = TREASURY
    stub_faucet_429
    stub_treasury_transfer_success
    stub_balances_sequence("1", "2")
    post deposit_path # the 429 sets the cooldown (treasury covered this one)

    post deposit_path # second POST lands inside the cooldown window

    assert_redirected_to new_deposit_path
    assert_match(/short break/i, flash[:alert])
    # Exactly one funding call each from the FIRST deposit — none from the second.
    assert_requested :post, FAUCET_URL, times: 1
    assert_requested :post, "#{SDP_URL}/v1/payments/transfers", times: 1
  end

  # -- scenario 6: cooldown UI ------------------------------------------------

  test "deposit page shows a disabled countdown button within 60s of a faucet 429" do
    stub_faucet_429
    stub_balances_sequence("1")
    post deposit_path # sets session[:last_faucet_429_at]

    get new_deposit_path

    assert_response :success
    assert_match "Faucet cooling down — try again in", response.body
    assert_match "disabled", response.body
    assert_no_match(/Add 0.1 SOL/, response.body) # the live button is gone
  end

  test "deposit page shows the live button when no cooldown applies" do
    get new_deposit_path

    assert_response :success
    assert_match "Add 0.1 SOL", response.body
    assert_no_match(/Faucet cooling down/, response.body)
  end

  # -- guard -------------------------------------------------------------------

  test "deposit without a ready wallet redirects home without calling anything" do
    @user.update!(sdp_wallet_id: nil, wallet_address: nil, sdp_provisioning_state: "pending")

    post deposit_path

    assert_redirected_to root_path
    assert_match(/wallet is still being set up/i, flash[:alert])
    assert_not_requested :post, FAUCET_URL
  end

  test "deposit page without a ready wallet redirects home too" do
    @user.update!(sdp_wallet_id: nil, wallet_address: nil, sdp_provisioning_state: "pending")

    get new_deposit_path

    assert_redirected_to root_path
    assert_match(/wallet is still being set up/i, flash[:alert])
  end

  private

  def create_user
    user = User.create!(name: "Depositor", email_address: "depositor@example.com", password: "secret123")
    user.update!(sdp_wallet_id: WALLET_ID, wallet_address: ADDRESS, sdp_provisioning_state: "ready")
    user
  end

  # --- faucet stubs ---

  def stub_faucet_success
    stub_request(:post, FAUCET_URL)
      .with { |req| JSON.parse(req.body)["method"] == "requestAirdrop" }
      .to_return(
        status: 200,
        headers: { "Content-Type" => "application/json" },
        body: { jsonrpc: "2.0", result: "5sigAirdrop111", id: 1 }.to_json
      )
  end

  def stub_faucet_429
    stub_request(:post, FAUCET_URL).to_return(status: 429, body: "Too Many Requests")
  end

  def stub_faucet_unavailable
    stub_request(:post, FAUCET_URL).to_return(status: 500, body: "oops")
  end

  # --- SDP stubs ---

  def stub_treasury_transfer_success
    stub_request(:post, "#{SDP_URL}/v1/payments/transfers").to_return(
      status: 201,
      headers: { "Content-Type" => "application/json" },
      body: {
        data: {
          transfer: {
            id: "tr_1", status: "confirmed", signature: "5sigTreasury222",
            token: "SOL", amount: "1", source: TREASURY, destination: ADDRESS
          }
        },
        meta: {}
      }.to_json
    )
  end

  # Each argument is the SOL ui_amount for one successive balances response;
  # WebMock repeats the last response for any further requests.
  def stub_balances_sequence(*amounts)
    responses = amounts.map do |amount|
      {
        status: 200,
        headers: { "Content-Type" => "application/json" },
        body: {
          data: {
            walletBalances: {
              walletId: WALLET_ID,
              address: ADDRESS,
              balances: [ { token: "SOL", mint: "So111", amount: (amount.to_f * 1_000_000_000).to_i.to_s,
                           uiAmount: amount, decimals: 9 } ]
            }
          },
          meta: {}
        }.to_json
      }
    end
    stub_request(:get, "#{SDP_URL}/v1/payments/wallets/#{WALLET_ID}/balances").to_return(*responses)
  end
end
