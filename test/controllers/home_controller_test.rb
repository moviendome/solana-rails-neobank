require "test_helper"
require "webmock/minitest"

class HomeControllerTest < ActionDispatch::IntegrationTest
  BASE_URL = ENV.fetch("SDP_API_BASE_URL") # http://127.0.0.1:8787 (test_helper)

  teardown do
    WebMock.reset!
  end

  test "unauthenticated visitor is redirected to sign-in" do
    get root_path
    assert_redirected_to new_session_path
  end

  test "signed-in user without a wallet sees the setting-up state" do
    sign_in_as create_user

    get root_path

    assert_response :success
    assert_match "Leo Demo", response.body
    assert_match "Setting up your account", response.body
    assert_match 'http-equiv="refresh"', response.body
    assert_no_match(/Balance unavailable/, response.body)
  end

  test "signed-in user with a wallet sees the SOL balance and truncated address" do
    sign_in_as create_user(wallet: true)
    stub_balances([
      { token: "SOL", mint: "So111", amount: "1500000000", uiAmount: "1.5", decimals: 9 },
      { token: "USDC", mint: "EPj", amount: "2000000", uiAmount: "2", decimals: 6 }
    ])

    get root_path

    assert_response :success
    assert_match "1.5", response.body
    assert_match "SOL", response.body
    assert_match "7g4P…8xyz", response.body # truncated middle
    assert_match "Copy", response.body
    assert_no_match(/Setting up your account/, response.body)
  end

  test "balances response without a SOL entry renders unavailable, never 0" do
    sign_in_as create_user(wallet: true)
    stub_balances([
      { token: "USDC", mint: "EPj", amount: "2000000", uiAmount: "2", decimals: 6 }
    ])

    get root_path

    assert_response :success
    assert_match "Balance unavailable", response.body
    assert_no_match(/\b0(\.0+)?\s*SOL/, response.body)
  end

  test "SDP down during balance fetch renders unavailable, not a 500" do
    sign_in_as create_user(wallet: true)
    stub_request(:get, "#{BASE_URL}/v1/payments/wallets/wal_123/balances")
      .to_raise(Errno::ECONNREFUSED)

    get root_path

    assert_response :success
    assert_match "Balance unavailable", response.body
  end

  private

  def create_user(wallet: false)
    user = User.create!(name: "Leo Demo", email_address: "leo@example.com", password: "secret123")
    user.update!(sdp_wallet_id: "wal_123", wallet_address: "7g4PublicKeyBase58xyz") if wallet
    user
  end

  def stub_balances(balances)
    stub_request(:get, "#{BASE_URL}/v1/payments/wallets/wal_123/balances")
      .with(headers: { "Authorization" => "Bearer test-key" })
      .to_return(
        status: 200,
        headers: { "Content-Type" => "application/json" },
        body: {
          data: {
            walletBalances: {
              walletId: "wal_123",
              address: "7g4PublicKeyBase58xyz",
              balances: balances
            }
          },
          meta: {}
        }.to_json
      )
  end
end
