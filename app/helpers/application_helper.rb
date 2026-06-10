module ApplicationHelper
  # Shortens a long identifier (e.g. a Solana address) by keeping the ends:
  # "7g4PublicKeyBase58" → "7g4P…se58". Returns nil for blank values.
  def truncate_middle(value, head: 4, tail: 4)
    return nil if value.blank?
    return value if value.length <= head + tail + 1

    "#{value.first(head)}…#{value.last(tail)}"
  end

  # Solana Explorer link for a transaction signature. The ?cluster=devnet
  # param is REQUIRED (KTD3) — without it the explorer looks at mainnet and
  # renders "transaction not found".
  def solana_explorer_tx_url(signature)
    "https://explorer.solana.com/tx/#{signature}?cluster=devnet"
  end
end
