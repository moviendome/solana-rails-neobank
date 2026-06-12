# Lamport

*Banking on rails. Solana rails.*

A neighborhood neo-bank built on the [Solana Developer Platform](https://github.com/solana-foundation/solana-developer-platform) (SDP) in plain Rails 8 — **episode 1** of a build-in-public series. The name is the joke: lamports are SOL's smallest unit, and this bank runs on them.

This is the consumer side of SDP that nothing else demos: not the platform itself, but a builder **shipping a product on its public API**. Sign up and a real Solana custody wallet is provisioned for you. Deposit devnet SOL, send money to other users with on-chain proof, and set up recurring payments that fire real transfers on a schedule. Every balance is a real on-chain balance — no internal ledger, nothing mocked that claims to be real. Screens update live without polling — a watcher process treats the chain as a doorbell and re-fetches from SDP ([architecture](docs/architecture.md)).

## The arc

> ![Lamport home — live balance with an indicative USD line, quick actions, latest activity](docs/images/home.png)
> *The arc: signup → wallet → deposit → send with explorer proof → recurring rent firing on schedule.*

1. **Signup** — a Rails user is created and a custody wallet is provisioned in the background ("Setting up your account…" → balance card).
2. **Deposit** — devnet faucet first; a pre-funded treasury wallet silently covers faucet rate limits.
3. **Send** — P2P transfer between app users, confirmed synchronously, with a Solana Explorer proof link.
4. **Recurring** — a "rent" schedule fires real SDP transfers per period, visible in both users' activity feeds, cancellable.

The scripted demo walkthrough is in [`docs/demo-script.md`](docs/demo-script.md), and the build story is on the blog: [From a Solana Workshop to a Neo-Bank Demo on Rails](https://moviendo.me/lamport-from-a-solana-workshop-to-a-neo-bank-demo-on-rails).

## Architecture in 10 lines

1. **Wallet-per-user**: signup enqueues an idempotent Solid Queue job that calls `POST /v1/wallets`; the user row stores the wallet id + address.
2. **PORO SDP client** (`app/services/sdp/client.rb`): zero-dependency `Net::HTTP`, typed errors, explicit timeouts — this is all it takes, no SDK.
3. Reads retry once; **writes never retry** — SDP has no idempotency key, so a re-sent transfer is a potential double-spend.
4. Transfers are a three-state UI: processing → confirmed (explorer link) | failed; a timeout reconciles against `GET /v1/payments/transfers` instead of retrying.
5. A per-user in-flight lock (atomic `UPDATE … WHERE`) blocks concurrent sends.
6. **Recurrence is Rails-scheduled** (Solid Queue recurring task → tick job), *not* SDP's recurring-payments API.
7. Why: on SDP v0.27 that API is records-only — rows stick in `pending_activation`, no execution engine exists. Scheduling it yourself is the honest pattern a real customer builds today.
8. Each tick claims a unique `(schedule, period)` row before any SDP call — duplicate ticks collide on the index and make zero API calls.
9. The activity feed renders SDP's transfer list verbatim; it merges on-chain history, so airdrops surface as deposits for free.
10. Rails 8 defaults everywhere: built-in auth, SQLite, Hotwire, Solid Queue. No Redis, no Sidekiq, no JS build step.

## Prerequisites

A local SDP stack ([repo](https://github.com/solana-foundation/solana-developer-platform)) with its API on `:8787`:

```bash
# in solana-developer-platform/
pnpm install && pnpm db:postgres:up
pnpm --filter @sdp/api db:postgres:bootstrap
pnpm --filter @sdp/api db:seed:local
CI=1 DOPPLER_RUN_ACTIVE=1 pnpm dev      # CI=1 + DOPPLER_RUN_ACTIVE=1 skip Doppler; API on :8787
```

> **Seed caveat:** until upstream [PR #428](https://github.com/solana-foundation/solana-developer-platform/pull/428) lands, `db:seed:local` needs the repair steps described there (the seed fails partway and must be patched/re-run). Check whether it has merged before filing anything.

You also need Ruby (see `.ruby-version`) — and nothing else: no Redis, no Docker for the app.

## Setup

```bash
bin/setup --skip-server

export SDP_API_BASE_URL=http://127.0.0.1:8787   # default — only set it if yours differs
export SDP_API_KEY=sk_test_...                   # the seeded local api_admin key
export SDP_CUSTODY_PROVIDER=privy                # wallet-per-user needs a managed provider (see below)

bin/demo-setup        # demo users Ana + Leo, treasury wallet, faucet funding (idempotent)
export TREASURY_WALLET_ID=...                    # printed by bin/demo-setup — deposit fallback

DEMO_FAST_INTERVALS=1 bin/dev                    # seconds-scale recurring intervals for the demo
bin/solana_monitor                               # second terminal — realtime wallet watcher
```

`bin/dev` runs Solid Queue inside Puma (`SOLID_QUEUE_IN_PUMA=1`), so recurring payments fire without a separate worker. Leave `DEMO_FAST_INTERVALS` unset for sane (hourly+) interval floors.

`bin/solana_monitor` keeps screens live: it holds an `accountSubscribe` WebSocket per user wallet (public devnet WS by default; set `SOLANA_WS_URL` to a Helius `wss://devnet…` URL for a sturdier connection) and broadcasts Turbo Stream updates — fetched from SDP, never from the chain — over Solid Cable. Without it the app still works; balances and activity are simply as fresh as the last page load.


## Known limitation (v0.27 upstream)

SDP's `local` custody provider supports exactly **one wallet per project** (`supportsAdditionalWalletCreation: false` — the only provider without it). Wallet-per-user therefore requires a managed custody provider; Privy, Coinbase CDP, and Turnkey have free individual tiers and work with this app unchanged. Two further local-dev notes: custody routes hang under `wrangler dev` (workerd) but work on SDP's Node runtime, and the first wallet call after API boot is slow. Both are documented upstream-facing in the build-in-public friction log.

## A note on the production pattern

This demo runs on the **seeded `api_admin` key** because `POST /v1/wallets` requires `custody:admin` — a local-dev convenience, never the production shape. A real app would use a least-privilege `api_developer` key created with `provisionWallet: true`, keep it in a secrets manager, and never let it near a browser. The key here lives in env vars, server-side only.

## Tests

```bash
bin/rails test
```

Everything is stubbed (WebMock) — the suite never touches a live SDP stack or devnet.

## License

[MIT](LICENSE).
