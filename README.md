# SpendGuard — a least-privilege payment vault for autonomous agents

**Aevum Builder Challenge #1 · QDay Aevum testnet (chain 44005)**

> Give your agent a *session key*, not your wallet.
> SpendGuard lets a principal fund a vault with tUSD8 and authorise an
> autonomous agent to spend from it — but only inside a narrow policy that is
> enforced **on-chain**: a per-transaction cap, a daily cap, an expiry, and a
> payee allowlist, with instant revocation and a complete on-chain audit trail.

## The problem

An autonomous agent that pays for services, data, or compute needs spending
power. The usual options are both bad:

- **Hand the agent a funded wallet** — a bug, a prompt injection, or a leaked
  key drains everything, instantly and irreversibly.
- **Approve every payment by hand** — the agent is no longer autonomous.

SpendGuard is the middle path: the agent holds a *separate, low-privilege
session key*. The principal's key never enters the agent process. The worst
case of a compromised or misbehaving agent is bounded by math, not trust:
`min(per-tx cap, remaining daily cap, time to expiry, allowlisted payees only)`.

## How it works

```
Principal ──deposit tUSD8──► SpendGuardVault ──pay()──► Payee (allowlisted)
   │                              ▲
   │ setPolicy / addPayee /       │ enforces: active? not revoked? not
   │ revoke (instant)             │ expired? allowlist? per-tx cap?
   └──────────────────────────────┘ daily cap? balance?
Agent (session key) ──── pay(to, amount) ────┘
```

1. **Deposit** — the principal deposits tUSD8 into `SpendGuardVault`.
2. **Grant** — the principal calls `setPolicy(sessionKey, perTxCap, dailyCap,
   expiry, agentId)`. The `agentId` binds the policy to the agent's ERC-8004
   identity; `setIdentityRegistry` records the registry address.
3. **Spend** — the agent (a Python runner in `agent/`) pays invoices by calling
   `pay(to, amount)` with the session key. Checks run in a fixed order and any
   violation reverts with a **typed error** (`AbovePerTxCap`, `AboveDailyCap`,
   `PolicyExpired`, `PayeeNotAllowed`, `KeyRevoked`, …). A reverted payment is
   still mined — the failed transaction is a permanent, timestamped
   **rejection receipt** on the explorer.
4. **Control** — the principal can `revoke()` the key instantly, rotate it
   (`revoke` + `setPolicy` on a fresh key), edit the allowlist, or `withdraw()`
   everything at any time. Sovereignty is never suspended.
5. **Audit** — every deposit, policy grant, payment, and revocation emits an
   event; the whole history is reconstructible from the explorer alone.

Multiple session keys can run against one vault, each with independent caps
and its own allowlist (covered by tests).

## Repository layout

| Path | Contents |
|---|---|
| `src/SpendGuardVault.sol` | The vault: policy engine + payment enforcement |
| `src/mocks/MockERC20.sol` | Clearly-labelled tUSD8 stand-in (tests + mock-stack demos) |
| `test/SpendGuardVault.t.sol` | **37 Foundry tests** — every success path and every rejection path |
| `script/DeploySpendGuard.s.sol` | Primary deploy: vault wired to the **real tUSD8** on Aevum |
| `script/DeployMockStack.s.sol` | Fallback deploy: mock token + vault (local demo / Aevum demo) |
| `agent/spendguard_agent.py` | Agent runner (Python + web3): `demo`, `pay`, `run-queue`, `status` |
| `agent/invoices.example.json` | Example invoice queue for `run-queue` |
| `demo/` | Recorded demo evidence: `demo-results.json`, `TRANSCRIPT.md`, `queue-smoke.log` |
| `docs/dashboard.html` | Static dashboard rendering the demo results |

## Quickstart

### 1. Contract tests (no chain needed)

```bash
forge build
forge test        # 37 passed, 0 failed
```

The suite covers: deposits/withdrawals, principal-only guards, happy-path
payments (including exact-cap boundaries), **all rejection paths** (above
per-tx cap, above daily cap, after expiry — including the exact expiry second,
non-allowlisted payee, removed payee, after revoke, non-session key, zero
amount, insufficient vault balance), the UTC day-window reset, revoke →
re-authorise, key rotation, per-key cap/allowlist independence, the ERC-8004
registry setter, and a fuzz test over in-policy payments.

### 2. Local end-to-end demo (anvil)

```bash
anvil &                                                            # local chain
forge script script/DeployMockStack.s.sol --rpc-url anvil \
  --broadcast --private-key <anvil-account-0-key>

python3 -m venv agent/.venv && agent/.venv/bin/pip install web3
RPC_URL=http://127.0.0.1:8545 \
VAULT_ADDRESS=<vault> TOKEN_ADDRESS=<mock-token> \
PRINCIPAL_PK=<anvil-account-0-key> \
agent/.venv/bin/python agent/spendguard_agent.py demo
```

The demo funds the vault (500), grants the session key a policy
(50/tx, 120/day, 7-day expiry, agent id 8004), then runs the four flows:

| Flow | Action | Result |
|---|---|---|
| 1 | Pay 40 (within caps) | ✅ settled |
| 2 | Pay 60 (per-tx cap 50) | ⛔ reverted `AbovePerTxCap` |
| 3 | Pay 10 after policy expiry | ⛔ reverted `PolicyExpired` |
| 4 | Pay 10 after principal revokes | ⛔ reverted `KeyRevoked` |

Recorded run (local anvil, chain 31337): all four flows **MATCH** —
see `demo/TRANSCRIPT.md` / `demo/demo-results.json`. The invoice-queue mode
was smoke-tested on the same stack: 25 paid, 5 rejected (`PayeeNotAllowed`),
45 paid (`demo/queue-smoke.log`).

## Aevum testnet deployment

Network parameters (verified live against the RPC):

| Parameter | Value |
|---|---|
| Chain ID | `44005` |
| RPC | https://rpc-test.qday.info |
| Explorer | https://explorer-test.qday.info (Blockscout) |
| Gas token | tQDAY |
| tUSD8 (real) | `0x456569838f1d43009A91ebA4263147Afd7233483` (6 decimals) |
| Principal / deployer wallet | `0x302E7AFeacdB18Ac245f2676802C7E591F019EE1` (dedicated testnet-only) |
| Agent session key | `0x7331CB16Ee9D966b5faBCDfbC728c56c2E407FEF` (dedicated, low-privilege) |

**Status (11 Dec 2026, submission day): deployment simulated end-to-end
against live Aevum state — broadcast is pending exactly one external step.**
Both deploy scripts complete Foundry's live-state simulation successfully;
nothing has been broadcast (deployer nonce is still 0). The blocker is gas
funding, re-checked daily from 23 Nov to 11 Dec 2026 — the full dated log is
in `faucet-watch.md` (official faucet `paused()=true`, 0 tQDAY, every day of
the build window, including a final check on 11 Dec 2026 09:20 WIB):

- The official faucet contract (`0xE5074CBbd046AFb491EB8692abD6cF7ECCC6dEE5`)
  is currently **paused with a 0 tQDAY balance** (verified on-chain), and its
  web flow additionally requires the recipient to hold mainnet funds
  (≈0.0001 ETH / 1 USDT / 1 USDC) as an anti-abuse gate — incompatible with a
  clean testnet-only wallet and a $0-real-money build.
- The moment the faucet unpauses (or any tQDAY reaches the deployer), the
  remaining steps are copy-paste:

```bash
export AEVUM_DEPLOYER_PK=<testnet-wallet-key>   # key stays in a 600 file
# A) mock stack (self-contained demo), or B) real-tUSD8 wiring:
forge script script/DeployMockStack.s.sol  --rpc-url aevum --broadcast --private-key $AEVUM_DEPLOYER_PK
forge script script/DeploySpendGuard.s.sol --rpc-url aevum --broadcast --private-key $AEVUM_DEPLOYER_PK

# Verify source on Blockscout:
forge verify-contract <VAULT> src/SpendGuardVault.sol:SpendGuardVault \
  --chain 44005 --verifier blockscout \
  --verifier-url https://explorer-test.qday.info/api \
  --constructor-args $(cast abi-encode "constructor(address)" <TOKEN>)

# Run the same 4-flow demo on Aevum:
RPC_URL=https://rpc-test.qday.info VAULT_ADDRESS=<vault> TOKEN_ADDRESS=<token> \
PRINCIPAL_KEY_FILE=keys/principal.json EXPLORER_URL=https://explorer-test.qday.info \
agent/.venv/bin/python agent/spendguard_agent.py demo
```

Why the mock stack exists: the real tUSD8 is a permissioned-mint token with
no public faucet route, so a *funded* end-to-end demo on Aevum runs against
the clearly-labelled `MockERC20` deployed on Aevum itself — while the vault
(the actual product) is token-agnostic and the primary script wires the real
tUSD8 unchanged.

## Security notes

- Checks-effects-interactions in `pay()`; reentrancy lock on all
  token-moving functions; transfer helpers tolerate non-bool-returning
  (USDT-style) tokens.
- Policy check order is fixed and documented, so revert reasons are
  deterministic and decodable by the agent (the runner maps every typed error
  to a human-readable verdict).
- The session key is a fresh, dedicated key whose private material lives in a
  `600`-permission file, never in the repo (see `.gitignore`); the principal
  key is only used by the setup/lifecycle commands, never by the paying path.
- Test tokens only; no mainnet assets are involved anywhere in this project.

## Roadmap

- Bind policies to a live ERC-8004 registry on Aevum as soon as a registry
  deployment is published (the vault already carries the registry address +
  per-policy agent id).
- Merchant invoice signing (EIP-712) so payees can present verifiable
  invoices to the agent runner.
- Multi-token vaults and per-payee sub-caps.

## License

MIT
