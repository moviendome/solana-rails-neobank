# The provisioning state machine columns Solrengine::Sdp::WalletOwner expects
# (pending → provisioning → ready | failed). The demo already had
# sdp_wallet_id and wallet_address; only the two state columns are new.
class AddSdpProvisioningToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :sdp_provisioning_state, :string, default: "pending", null: false
    add_column :users, :sdp_provisioning_error, :string

    add_index :users, :sdp_provisioning_state

    # Backfill: rows provisioned under the old hand-rolled flow (wallet id +
    # address present) are ready; everything else starts pending.
    reversible do |dir|
      dir.up do
        execute <<~SQL
          UPDATE users
          SET sdp_provisioning_state = 'ready'
          WHERE sdp_wallet_id IS NOT NULL AND sdp_wallet_id != ''
            AND wallet_address IS NOT NULL AND wallet_address != ''
        SQL
      end
    end
  end
end
