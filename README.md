# SDP Neo-Bank Demo

A neo-bank built on the [Solana Developer Platform](https://github.com/solana-foundation/solana-developer-platform) in plain Rails 8 — episode 1 of a build-in-public series.

Sign up and a real Solana custody wallet is provisioned for you. Deposit devnet SOL, send money to other users with on-chain proof, and set up recurring payments that fire automatically. Every balance is a real on-chain balance — no internal ledger.

> **Status: under construction.** This README grows with the build. The full story — including the architecture choices and every trap we hit — ships with episode 1.

## Stack

- Rails 8 (built-in auth, Hotwire, SQLite, Solid Queue — no extra services)
- [SDP](https://github.com/solana-foundation/solana-developer-platform) running locally as the fintech backend (custody, payments)
- Solana devnet

## Prerequisites

A running local SDP stack — see the SDP repo. Short version:

```bash
# in solana-developer-platform/
pnpm install && pnpm db:postgres:up
pnpm --filter @sdp/api db:postgres:bootstrap && pnpm --filter @sdp/api db:seed:local
CI=1 DOPPLER_RUN_ACTIVE=1 pnpm dev   # API on :8787
```

## Setup

```bash
bin/setup
export SDP_API_BASE_URL=http://127.0.0.1:8787   # default
export SDP_API_KEY=sk_test_...                   # seeded local dev key
bin/rails server
```

More to come.
