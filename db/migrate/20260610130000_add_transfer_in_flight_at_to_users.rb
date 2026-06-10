class AddTransferInFlightAtToUsers < ActiveRecord::Migration[8.1]
  def change
    # Per-user in-flight transfer lock (see TransferLock). Set while a P2P
    # send is talking to SDP; NULL means no transfer is in progress.
    add_column :users, :transfer_in_flight_at, :datetime
  end
end
