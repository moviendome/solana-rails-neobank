require "test_helper"
require "webmock/minitest"

class BalancesControllerTest < ActionDispatch::IntegrationTest
  BASE_URL = ENV.fetch("SDP_API_BASE_URL")

  teardown do
    WebMock.reset!
  end

  test "renders the SOL balance inside the balance turbo-frame" do
    sign_in_as create_user(wallet: true)
    stub_balances([
      { token: "SOL", mint: "So111", amount: "1500000000", uiAmount: "1.5", decimals: 9 },
      { token: "USDC", mint: "EPj", amount: "2000000", uiAmount: "2", decimals: 6 }
    ])

    get balance_path

    assert_response :success
    assert_match %r{<turbo-frame id="balance">}, response.body
    assert_match "1.5", response.body
    assert_match "SOL", response.body
    # Masked by default with an eye toggle; the value stays in the DOM (CSS-hidden)
    assert_match 'data-controller="balance-visibility"', response.body
    assert_match 'data-revealed="false"', response.body
    assert_match "balance__eye", response.body
  end

  test "balance shows an indicative USD line when Jupiter prices SOL" do
    sign_in_as create_user(wallet: true)
    stub_balances([
      { token: "SOL", mint: "So111", amount: "1500000000", uiAmount: "1.5", decimals: 9 }
    ])
    stub_request(:get, "https://api.jup.ag/price/v3")
      .with(query: hash_including({}))
      .to_return(
        status: 200,
        headers: { "Content-Type" => "application/json" },
        body: { Sol::SOL_MINT => { "usdPrice" => 100.0 } }.to_json
      )

    get balance_path

    assert_response :success
    assert_match "≈ $150.00", response.body
    assert_match "balance__usd", response.body
    assert_match "Indicative", response.body
  end

  test "Jupiter unavailable renders SOL alone — no empty USD shell" do
    sign_in_as create_user(wallet: true)
    stub_balances([
      { token: "SOL", mint: "So111", amount: "1500000000", uiAmount: "1.5", decimals: 9 }
    ])
    stub_request(:get, "https://api.jup.ag/price/v3")
      .with(query: hash_including({}))
      .to_timeout

    get balance_path

    assert_response :success
    assert_match "1.5", response.body
    assert_no_match(/≈/, response.body)
    assert_no_match(/balance__usd/, response.body)
  end

  test "balances response without a SOL entry renders unavailable, never 0" do
    sign_in_as create_user(wallet: true)
    stub_balances([
      { token: "USDC", mint: "EPj", amount: "2000000", uiAmount: "2", decimals: 6 }
    ])

    get balance_path

    assert_response :success
    assert_match "Balance unavailable", response.body
    assert_no_match(/\b0(\.0+)?\s*SOL/, response.body)
  end

  test "SDP down renders unavailable inside the frame, not a 500" do
    sign_in_as create_user(wallet: true)
    stub_request(:get, "#{BASE_URL}/v1/payments/wallets/wal_123/balances")
      .to_raise(Errno::ECONNREFUSED)

    get balance_path

    assert_response :success
    assert_match "Balance unavailable", response.body
  end

  test "wallet-less user is redirected" do
    sign_in_as create_user

    get balance_path

    assert_redirected_to root_path
  end

  private

  def create_user(wallet: false)
    user = User.create!(name: "Leo Demo", email_address: "leo@example.com", password: "secret123")
    user.update!(sdp_wallet_id: "wal_123", wallet_address: "7g4PublicKeyBase58xyz", sdp_provisioning_state: "ready") if wallet
    user
  end

  def stub_balances(balances)
    stub_request(:get, "#{BASE_URL}/v1/payments/wallets/wal_123/balances")
      .to_return(
        status: 200,
        headers: { "Content-Type" => "application/json" },
        body: {
          data: {
            walletBalances: { walletId: "wal_123", address: "7g4PublicKeyBase58xyz", balances: balances }
          },
          meta: {}
        }.to_json
      )
  end
end
