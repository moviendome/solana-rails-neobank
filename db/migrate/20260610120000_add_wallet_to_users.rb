class AddWalletToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :sdp_wallet_id, :string
    add_column :users, :wallet_address, :string
  end
end
