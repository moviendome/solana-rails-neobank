# frozen_string_literal: true

require "test_helper"
require "webmock/minitest"

class ProvisionWalletJobTest < ActiveJob::TestCase
  BASE_URL = ENV.fetch("SDP_API_BASE_URL") # http://127.0.0.1:8787 (test_helper)

  teardown do
    WebMock.reset!
  end

  test "sets sdp_wallet_id and wallet_address from the SDP response" do
    user = users(:one)
    stub_wallet_list # no pre-existing wallet under this label

    stub = stub_request(:post, "#{BASE_URL}/v1/wallets")
      .with(
        body: { label: "user-#{user.id}" }.to_json,
        headers: { "Authorization" => "Bearer test-key", "Content-Type" => "application/json" }
      )
      .to_return(
        status: 201,
        headers: { "Content-Type" => "application/json" },
        body: {
          data: {
            wallet: {
              id: "row-1",
              walletId: "wal_123",
              publicKey: "7g4PublicKeyBase58xyz",
              label: "user-#{user.id}",
              status: "active"
            }
          },
          meta: {}
        }.to_json
      )

    ProvisionWalletJob.perform_now(user)

    assert_requested stub
    user.reload
    assert_equal "wal_123", user.sdp_wallet_id
    assert_equal "7g4PublicKeyBase58xyz", user.wallet_address
  end

  test "is idempotent: makes no SDP call when the wallet already exists" do
    user = users(:one)
    user.update!(sdp_wallet_id: "wal_existing", wallet_address: "ExistingAddr111")

    # No stub registered: WebMock would reject any HTTP attempt outright.
    ProvisionWalletJob.perform_now(user)

    assert_not_requested :post, "#{BASE_URL}/v1/wallets"
    assert_not_requested :get, "#{BASE_URL}/v1/wallets"
    user.reload
    assert_equal "wal_existing", user.sdp_wallet_id
    assert_equal "ExistingAddr111", user.wallet_address
  end

  test "adopts an SDP wallet already labeled for the user instead of creating a duplicate" do
    user = users(:one)
    stub_wallet_list(wallet_row("wal_orphan", "OrphanAddr999", "user-#{user.id}"))
    # No POST stub: creating would be a duplicate-wallet bug and fails loudly.

    ProvisionWalletJob.perform_now(user)

    assert_not_requested :post, "#{BASE_URL}/v1/wallets"
    user.reload
    assert_equal "wal_orphan", user.sdp_wallet_id
    assert_equal "OrphanAddr999", user.wallet_address
  end

  test "a create timeout retries and the retry adopts the wallet the lost create made" do
    user = users(:one)
    # Attempt 1 sees no wallet; attempt 2 sees the one the timed-out create
    # actually produced upstream.
    stub_request(:get, "#{BASE_URL}/v1/wallets").to_return(
      wallet_list_response,
      wallet_list_response(wallet_row("wal_late", "LateAddr111", "user-#{user.id}"))
    )
    create_stub = stub_request(:post, "#{BASE_URL}/v1/wallets").to_timeout

    assert_enqueued_with(job: ProvisionWalletJob) do
      ProvisionWalletJob.perform_now(user) # attempt 1: create times out → retry
    end
    assert_nil user.reload.sdp_wallet_id

    ProvisionWalletJob.perform_now(user) # the retry

    assert_requested create_stub, times: 1 # never created twice
    user.reload
    assert_equal "wal_late", user.sdp_wallet_id
    assert_equal "LateAddr111", user.wallet_address
  end

  test "schedules a retry and leaves the user wallet-less when SDP is down" do
    user = users(:one)
    stub_wallet_list
    stub_request(:post, "#{BASE_URL}/v1/wallets").to_raise(Errno::ECONNREFUSED)

    assert_enqueued_with(job: ProvisionWalletJob) do
      ProvisionWalletJob.perform_now(user)
    end

    user.reload
    assert_nil user.sdp_wallet_id
    assert_nil user.wallet_address
  end

  test "raises Sdp::Unavailable once retry attempts are exhausted" do
    user = users(:one)
    stub_wallet_list
    stub_request(:post, "#{BASE_URL}/v1/wallets").to_raise(Errno::ECONNREFUSED)

    job = ProvisionWalletJob.new(user)
    # retry_on tracks attempts per exception group; 4 prior failures means
    # this run is the 5th and final attempt — it must re-raise, not re-enqueue.
    job.exception_executions = { "[Sdp::Unavailable, Sdp::Timeout]" => 4 }

    assert_raises(Sdp::Unavailable) { job.perform_now }
    assert_nil user.reload.sdp_wallet_id
  end

  private

  def wallet_row(wallet_id, public_key, label)
    { id: "row-#{wallet_id}", walletId: wallet_id, publicKey: public_key, label: label, status: "active" }
  end

  def wallet_list_response(*rows)
    {
      status: 200,
      headers: { "Content-Type" => "application/json" },
      body: { data: { wallets: rows }, meta: { total: rows.size } }.to_json
    }
  end

  def stub_wallet_list(*rows)
    stub_request(:get, "#{BASE_URL}/v1/wallets").to_return(wallet_list_response(*rows))
  end
end
