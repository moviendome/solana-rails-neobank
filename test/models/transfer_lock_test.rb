# frozen_string_literal: true

require "test_helper"

class TransferLockTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
  end

  test "acquire returns the written timestamp token and stamps the user" do
    token = TransferLock.acquire(@user)

    assert_kind_of Time, token
    assert_in_delta token, @user.reload.transfer_in_flight_at, 0.001
  end

  test "acquire returns nil while a fresh lock is held" do
    assert TransferLock.acquire(@user)
    assert_nil TransferLock.acquire(@user)
  end

  test "a stale lock can be re-acquired" do
    @user.update!(transfer_in_flight_at: 10.minutes.ago)

    assert TransferLock.acquire(@user)
  end

  test "release clears the lock only when the token still matches" do
    stale_token = TransferLock.acquire(@user)
    # The lock goes stale and another request re-acquires it…
    @user.update!(transfer_in_flight_at: 10.minutes.ago)
    fresh_token = TransferLock.acquire(@user)

    # …so the slow first request's release must be a no-op.
    TransferLock.release(@user, stale_token)
    assert_not_nil @user.reload.transfer_in_flight_at

    TransferLock.release(@user, fresh_token)
    assert_nil @user.reload.transfer_in_flight_at
  end
end
