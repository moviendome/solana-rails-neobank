# Shared wallet/transfer fixtures for tests that exercise the SDP transfer
# list (activity feed, controllers). One copy — the row shape mirrors SDP's
# /v1/payments/transfers response (paginated envelope: data IS the array).
module WalletTestHelper
  def create_wallet_user(name, email, wallet_id, address)
    user = User.create!(name: name, email_address: email, password: "secret123")
    user.update!(sdp_wallet_id: wallet_id, wallet_address: address, sdp_provisioning_state: "ready")
    user
  end

  def stub_transfer_list(rows, wallet_id:)
    stub_request(:get, "#{ENV.fetch("SDP_API_BASE_URL")}/v1/payments/transfers")
      .with(query: { "wallet" => wallet_id })
      .to_return(
        status: 200,
        headers: { "Content-Type" => "application/json" },
        body: { data: rows, meta: {} }.to_json
      )
  end

  def row(direction:, status:, signature:, source:, destination:, amount:)
    {
      id: "tr_#{signature || rand(1000)}", direction: direction, status: status,
      signature: signature, token: "SOL", amount: amount,
      source: source, destination: destination, createdAt: Time.current.iso8601
    }
  end
end
