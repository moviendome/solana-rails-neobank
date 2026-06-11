# Lamport — Architecture

Lamport is a dark, Revolut-style neo-bank demo built to showcase the
**Solana Developer Platform (SDP)** as a payments backend. It is a Rails 8
app with deliberately boring choices everywhere SDP is not involved: SQLite,
Hotwire, plain CSS with no build step, and the Solid* adapters. Money lives
on Solana devnet; the app holds no keys and keeps no balance tables.

**Stack:** Ruby 3.3 · Rails 8.1 · Hotwire (Turbo + Stimulus) · SQLite
(three databases: primary, queue, cable) · Solid Queue (inside Puma) ·
Solid Cable · `solrengine-realtime` + `solrengine-tokens` gems ·
WebMock-only test suite (186 runs / 793 assertions).

## The four rules

1. **SDP is the backend.** Every wallet, balance, transfer, and history read
   goes through the SDP API (`Sdp::Client`, a plain Net::HTTP PORO). The app
   never signs anything and never stores an amount — there is no `balances`
   table to drift out of sync.
2. **The chain is only a doorbell.** The realtime watcher subscribes to
   account changes via WebSocket, but a notification only *triggers* a
   re-fetch from SDP. Chain data never renders directly.
3. **Honest demo.** No fake states: balances show "unavailable" rather than
   `0.0`, failed transfers say "no money moved", the USD line is labeled
   indicative (mainnet price on devnet balances), and a live screen never
   regresses from good data to an error state.
4. **Zero build step.** One CSS file, importmap, no bundler — part of the
   Rails pitch the demo makes.

## System picture

```mermaid
flowchart LR
  subgraph dev["Your machine"]
    subgraph rails["bin/dev (Puma)"]
      app[Rails app + Solid Queue]
    end
    monitor["bin/solana_monitor<br/>(AccountMonitor × wallet)"]
    cable[("cable.sqlite3<br/>Solid Cable")]
    sdp["SDP API :8787<br/>(self-hosted)"]
    kora["Kora :8080<br/>fee payer"]
  end
  privy["Privy<br/>custody"]
  helius["Solana devnet RPC/WS"]
  jupiter["Jupiter price API"]
  browser["Browsers"]

  app -- "REST (api key)" --> sdp
  monitor -- "re-fetch on change" --> sdp
  sdp --> privy
  sdp --> kora
  sdp --> helius
  helius -- "accountSubscribe (WS)" --> monitor
  monitor -- "broadcast_update_to" --> cable
  cable -- "poll 0.1s" --> app
  app -- "Action Cable / Turbo Streams" --> browser
  app -- "SOL/USD (60s cache)" --> jupiter
  monitor -- "SOL/USD (60s cache)" --> jupiter
```

Three local processes: the SDP stack (API + Kora + Postgres/Redis, in the
`solana-developer-platform` repo), `bin/dev` (Puma with Solid Queue in-process),
and `bin/solana_monitor` (the realtime watcher). If the monitor is down,
screens are correct on page load — they just aren't live. That degradation
is deliberate: one liveness mechanism, no fallback polling.

## Key flows

### Wallet provisioning (signup)
Signup never blocks on SDP. `User#after_create_commit` enqueues
`ProvisionWalletJob`, which creates a per-user custody wallet (provider from
`SDP_CUSTODY_PROVIDER`; the demo uses Privy — SDP's `local` provider supports
exactly one wallet per project). The job is idempotent via label adoption:
it lists wallets and adopts an existing one with the user's label before
creating. The home page shows a "setting up" state that refreshes until the
wallet lands.

### Deposit ("Add money")
Tries the devnet faucet first (`Sdp::Faucet`, JSON-RPC `requestAirdrop`,
distinguishing timeout from rate-limit); when the faucet is dry it falls
back to a transfer from the treasury wallet (`TREASURY_WALLET_ID`), so the
user sees one outcome either way. The controller then polls SDP server-side
until the balance increases before flashing success.

### Transfer + receipt
Form POST → SDP transfer → **redirect** (PRG — Turbo silently drops a 200
render after POST) → receipt page reads a one-shot flash and renders
confirmed / pending / unknown. `TransferLock` tokens prevent double-submits,
and an attempt-window reconcile (excluding recurring signatures) resolves
"unknown" outcomes. Fees are sponsored by Kora; SDP v0.27 cannot execute
transfers on the native fee path.

### Recurring payments
Recurrence is Rails-scheduled (SDP's recurring API is records-only on
v0.27). Solid Queue's recurring task scans every 10s and enqueues
`RecurringTickJob`s; each tick **claims** its `(schedule, period)` row via a
unique index before any SDP call, so scan frequency affects latency, never
correctness. Three consecutive failures pause the schedule with a banner.

### Activity feed
`ActivityFeed` renders SDP's transfer list verbatim — SDP merges DB rows
with observed on-chain history, so airdrops and external deposits appear
with no app-side record. Labeling: inbound from an app user → "Received
from <name>"; unknown source → "Deposit"; outbound matching one of the
user's recurring execution signatures → "Recurring · <name>"; otherwise
"Sent to <name-or-truncated-address>". The builder is a PORO shared by the
controller and the realtime broadcaster (no `Current.user` inside).

### Realtime (the doorbell pipeline)
`bin/solana_monitor` re-scans wallet-ready users every 30s and holds one
`accountSubscribe` WebSocket per wallet (`AccountMonitor`, ~3s debounce,
5s reconnect). On a change it calls `Realtime::WalletBroadcaster`, which
re-fetches balance + transfers **from SDP** and broadcasts three Turbo
Stream updates on the per-wallet stream (`wallet_<address>`): latest
activity and the full feed first, then the balance (whose partial may wait
on a Jupiter price fetch). Rules baked in:

- **No broadcast on failure** — a failed SDP fetch keeps last good content.
- **Consumed doorbells retry** — the notification never re-fires, so the
  broadcaster retries 3× before giving up.
- **Dev cable is Solid Cable**, not `async` — broadcasts must cross from the
  monitor process to Puma, and the async adapter is in-process only.

Home and activity subscribe with `turbo_stream_from`; frames load once via
lazy `src` (with skeleton placeholders) and then update only when money
actually moves. There are no poll timers anywhere.

### USD display
`Sdp::Price` wraps `JupiterClient` (batch price API, 60s per-mint cache,
returns `{}` on any failure). SOL only, hero balance only, masked together
with the SOL amount by the eye toggle, absent when unpriceable. SDP's
payments balances endpoint carries no USD value, so pricing is client-side.

## Data model

| Model | Purpose |
|---|---|
| `User` | auth + `sdp_wallet_id` / `wallet_address` (the only chain linkage) |
| `Session` | Rails 8 built-in auth sessions |
| `RecurringPayment` / `RecurringExecution` | schedule + per-period claim rows (unique `(schedule, period)`) |
| `TransferLock` | one-shot tokens against transfer double-submits |
| `ActivityFeed` | PORO, not a table — builds feed entries from SDP rows |

No money tables. SDP (and ultimately the chain) is the source of truth.

## Directory map

```
app/services/sdp/        client.rb (HTTP), sol.rb (balance/format), faucet.rb,
                         price.rb (Jupiter), errors.rb
app/services/realtime/   wallet_broadcaster.rb — doorbell → SDP fetch → broadcasts
app/models/              activity_feed.rb, transfer_lock.rb, recurring_*.rb, user.rb
app/jobs/                provision_wallet_job.rb, dispatch_due_recurring_payments_job.rb,
                         recurring_tick_job.rb
app/javascript/controllers/  balance_visibility (eye toggle, localStorage),
                              refresh (provisioning state)
bin/solana_monitor       realtime watcher process
config/recurring.yml     10s recurring-payments scan (Solid Queue)
config/cable.yml         Solid Cable in dev (cross-process broadcasts)
docs/demo-script.md      the 3-minute recording run order
```

## Environment

| Variable | Purpose |
|---|---|
| `SDP_API_KEY` | seeded local `api_admin` key (required; dev convenience, never the production shape) |
| `SDP_API_BASE_URL` | SDP API (default `http://127.0.0.1:8787`) |
| `SDP_CUSTODY_PROVIDER` | custody provider for new wallets (demo: `privy`) |
| `TREASURY_WALLET_ID` | deposit fallback when the faucet is dry |
| `SOLANA_RPC_URL` | faucet RPC (devnet; Helius URL recommended) |
| `SOLANA_WS_URL` | monitor WebSocket (defaults to public devnet `wss://`) |
| `DEMO_FAST_INTERVALS` | seconds-scale recurring floors for demos |

## Testing

Everything is stubbed with WebMock — the suite never touches a live SDP
stack, devnet, or Jupiter (a default "no price" stub lives in
`test_helper.rb`; tests that care override it). Shared fixtures live in
`test/test_helpers/wallet_test_helper.rb`. Broadcasts are asserted with
turbo-rails' `capture_turbo_stream_broadcasts`. Tests run in parallel
workers against per-worker SQLite databases.

## Known limitations

- Devnet-only by design; the USD line applies a mainnet price (labeled).
- SDP v0.27 gaps the demo works around: no push channel for wallet activity
  (hence the chain doorbell), no USD in payments balances (hence Jupiter),
  single-wallet `local` custody (hence Privy), no native-fee transfer
  execution (hence Kora).
- The monitor has no half-open-socket detection (gem-level keepalive gap);
  a silently dead WebSocket means no live updates until restart.
