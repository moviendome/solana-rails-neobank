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
    assert_match 'data-controller="refresh"', response.body
    assert_no_match(/Balance unavailable/, response.body)
  end

  test "signed-in user with a wallet sees the live balance frame and truncated address" do
    sign_in_as create_user(wallet: true)

    get root_path

    assert_response :success
    assert_match %r{<turbo-frame[^>]+id="balance"[^>]+src="[^"]*/balance"}, response.body
    # Live updates ride the per-wallet Turbo Stream — no poll timers anywhere.
    assert_match "turbo-cable-stream-source", response.body
    assert_no_match(/data-controller="poll"/, response.body)
    assert_match %r{<turbo-frame[^>]+id="latest-activity"[^>]+src="[^"]*/activity/latest"}, response.body
    assert_match "Add money", response.body
    assert_match "Recurring", response.body
    assert_match "7g4P…8xyz", response.body # truncated middle
    assert_match "Copy", response.body
    assert_no_match(/Setting up your account/, response.body)
  end

  private

  def create_user(wallet: false)
    user = User.create!(name: "Leo Demo", email_address: "leo@example.com", password: "secret123")
    user.update!(sdp_wallet_id: "wal_123", wallet_address: "7g4PublicKeyBase58xyz", sdp_provisioning_state: "ready") if wallet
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
