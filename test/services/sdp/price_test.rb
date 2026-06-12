require "test_helper"
require "webmock/minitest"

module Sdp
  class PriceTest < ActiveSupport::TestCase
    JUPITER_URL = "https://api.jup.ag/price/v3"

    teardown { WebMock.reset! }

    test "sol_usd returns the Jupiter price as BigDecimal" do
      stub_jupiter(Price::SOL_MINT => { "usdPrice" => 142.37 })

      price = Price.sol_usd

      assert_instance_of BigDecimal, price
      assert_equal BigDecimal("142.37"), price
    end

    test "sol_usd is nil when Jupiter fails or omits the mint" do
      stub_request(:get, JUPITER_URL).with(query: hash_including({})).to_timeout
      assert_nil Price.sol_usd

      WebMock.reset!
      stub_jupiter({}) # 200 but no SOL key
      assert_nil Price.sol_usd
    end

    test "usd_value_of multiplies, and is nil-safe on both sides" do
      stub_jupiter(Price::SOL_MINT => { "usdPrice" => 100.0 })
      assert_equal BigDecimal("150"), Price.usd_value_of(BigDecimal("1.5"))

      assert_nil Price.usd_value_of(nil)

      WebMock.reset!
      stub_request(:get, JUPITER_URL).with(query: hash_including({})).to_raise(Errno::ECONNREFUSED)
      assert_nil Price.usd_value_of(BigDecimal("1.5"))
    end

    private

    def stub_jupiter(body)
      stub_request(:get, JUPITER_URL)
        .with(query: hash_including({}))
        .to_return(
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: body.to_json
        )
    end
  end
end
