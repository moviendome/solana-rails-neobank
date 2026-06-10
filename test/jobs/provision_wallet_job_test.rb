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
    user.reload
    assert_equal "wal_existing", user.sdp_wallet_id
    assert_equal "ExistingAddr111", user.wallet_address
  end

  test "schedules a retry and leaves the user wallet-less when SDP is down" do
    user = users(:one)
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
    stub_request(:post, "#{BASE_URL}/v1/wallets").to_raise(Errno::ECONNREFUSED)

    job = ProvisionWalletJob.new(user)
    # retry_on tracks attempts per exception group; 4 prior failures means
    # this run is the 5th and final attempt — it must re-raise, not re-enqueue.
    job.exception_executions = { "[Sdp::Unavailable, Sdp::Timeout]" => 4 }

    assert_raises(Sdp::Unavailable) { job.perform_now }
    assert_nil user.reload.sdp_wallet_id
  end
end
