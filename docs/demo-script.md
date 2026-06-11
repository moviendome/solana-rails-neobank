# The 3-minute demo — recording run order

Lamport, episode 1. Everything backstage happens **before** recording;
once the tape rolls there are zero setup steps (R7).

## Prerequisites checklist (before recording)

- [ ] **SDP stack up** — in `solana-developer-platform/`:
      `CI=1 DOPPLER_RUN_ACTIVE=1 pnpm dev` (API on :8787). Verify with
      `curl -s http://127.0.0.1:8787/health` or an authed wallets list.
- [ ] **Env** — `SDP_API_KEY` set to the seeded local key,
      `SDP_API_BASE_URL` left at the default `http://127.0.0.1:8787`.
- [ ] **`bin/demo-setup` run** — creates Ana + Leo (`ana@demo.bank` /
      `leo@demo.bank`, password `demo-password`), provisions their wallets,
      creates and faucet-funds the treasury. Re-running is safe. Copy the
      printed `export TREASURY_WALLET_ID=...` line into the app's env.
- [ ] **App running** — `DEMO_FAST_INTERVALS=1 TREASURY_WALLET_ID=... bin/dev`.
      `bin/dev` sets `SOLID_QUEUE_IN_PUMA=1` so recurring ticks fire inside
      Puma — no separate `bin/jobs` process to forget.
- [ ] **Realtime watcher running** — `bin/solana_monitor` in a second
      terminal (same env). This is what makes Ana's balance and activity
      update on camera without a reload. Look for `Solid Cable OK` and one
      `Subscribing to …` line per demo user. Optionally set `SOLANA_WS_URL`
      to a Helius `wss://devnet…` URL if the public devnet socket misbehaves.
- [ ] **Two browser profiles/windows** — one for the fresh signup, one signed
      in as Ana (for the received-money cut).
- [ ] Optional dry run: send 0.01 SOL once so the first on-camera confirm
      isn't the day's slowest.

## Scene list (~3 minutes)

1. **Signup** (0:00–0:25) — Create a fresh user (e.g. `leo2@demo.bank` or your
   own name). Land on home: the **"Setting up your account…"** spinner is the
   story — a custody wallet is being provisioned on Solana right now. It
   resolves to a 0-SOL balance card in a few seconds.

2. **Deposit** (0:25–0:50) — "Add money" → **Add 1 SOL**. Narrate the trick:
   faucet first, and if devnet rate-limits us the treasury silently covers it
   — the user sees one outcome either way. Balance card shows 1 SOL.

3. **Send to Ana** (0:50–1:30) — "Send money" → Ana → 0.25 SOL → Send.
   Confirmed screen: click **View proof on Solana Explorer** — a real
   transaction on devnet (the link already carries `?cluster=devnet`;
   without it the explorer would say "transaction not found").

4. **Cut to Ana** (1:30–1:50) — **wait a 3–5 second beat** after the send
   before cutting: SDP's transfer list merges on-chain history and the
   recipient side lags a moment. Ana's activity shows
   "Received from …  +0.25 SOL" with its own proof link.

5. **Recurring 'rent'** (1:50–2:40) — back to the sender: Recurring → New →
   Ana, **0.1 SOL, every 30 seconds (demo)**. Stay on the activity screen and
   let **two executions** land on camera (the feed auto-refreshes; rows are
   labeled "Recurring · Ana" with distinct explorer links). This is the
   climax: Rails + Solid Queue firing real SDP transfers on a schedule.

6. **Cancel** (2:40–3:00) — Recurring → Cancel. Copy notes an in-flight
   payment may still complete. No further rows appear. Done.

## Known gotchas (already handled, narrate if they show up)

- **Faucet 429** — the deposit falls back to the treasury transparently. If
  BOTH fail (treasury unfunded), the deposit button cools down for 60s: that
  means `bin/demo-setup` didn't get the treasury funded — re-run it off
  camera.
- **Balance lag** — the deposit polls balances (~5s) before claiming success;
  if it says "balance may take a moment", the home screen catches up on the
  next refresh. Don't panic-click.
- **Explorer cluster** — every proof link carries `?cluster=devnet` already;
  don't paste signatures into the explorer manually (defaults to mainnet).
- **Recurring interval floor** — the seconds-scale options only exist with
  `DEMO_FAST_INTERVALS=1`. If "Every 30 seconds (demo)" is missing, the app
  wasn't started with the flag.
- **No double-sends** — the submit button disables and a per-user lock blocks
  a second in-flight transfer; on a timeout the app reconciles against the
  transfer list instead of retrying (SDP has no idempotency key).
