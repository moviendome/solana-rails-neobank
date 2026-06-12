module ApplicationHelper
  # truncate_middle lives in WalletDisplay — shared with ActivityFeed.

  # Maps an activity feed entry to its icon kind (shared/_activity_icon).
  # In-flight and failed states win over the transfer type so the disc
  # reads as status at a glance.
  def activity_entry_kind(entry)
    return "pending" if entry.status == "processing"
    return "failed" if entry.status == "failed"
    return "recurring" if entry.label.start_with?("Recurring")
    return "deposit" if entry.label == "Deposit"

    entry.direction == "inbound" ? "received" : "sent"
  end

  # Solana Explorer link for a transaction signature. The ?cluster=devnet
  # param is REQUIRED (KTD3) — without it the explorer looks at mainnet and
  # renders "transaction not found".
  def solana_explorer_tx_url(signature)
    "https://explorer.solana.com/tx/#{signature}?cluster=devnet"
  end
end
