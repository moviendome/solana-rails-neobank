# frozen_string_literal: true

# Wallet-address display formatting shared by views (Rails auto-includes all
# helper modules) and by ActivityFeed, which builds feed labels outside any
# request context. One implementation, so the address a view renders always
# matches the address a feed label carries.
module WalletDisplayHelper
  # Shortens a long identifier (e.g. a Solana address) by keeping the ends:
  # "7g4PublicKeyBase58" → "7g4P…se58". Returns nil for blank values.
  def truncate_middle(value, head: 4, tail: 4)
    return nil if value.blank?
    return value if value.length <= head + tail + 1

    "#{value.first(head)}…#{value.last(tail)}"
  end
end
