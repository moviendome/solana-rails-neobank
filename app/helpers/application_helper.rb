module ApplicationHelper
  # Shortens a long identifier (e.g. a Solana address) by keeping the ends:
  # "7g4PublicKeyBase58" → "7g4P…se58". Returns nil for blank values.
  def truncate_middle(value, head: 4, tail: 4)
    return nil if value.blank?
    return value if value.length <= head + tail + 1

    "#{value.first(head)}…#{value.last(tail)}"
  end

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
