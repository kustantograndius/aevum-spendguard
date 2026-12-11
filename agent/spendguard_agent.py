#!/usr/bin/env python3
"""
SpendGuard agent runner.

An autonomous agent that pays invoices from a SpendGuardVault using ONLY a
low-privilege session key. The vault enforces the principal's policy on-chain
(per-tx cap, daily cap, expiry, payee allowlist, instant revocation) — the
agent cannot exceed it, and every rejection is a typed on-chain revert.

Commands:
  demo        Full scripted demonstration: policy setup by the principal, then
              4 flows — (1) in-policy payment settles, (2) above per-tx cap
              rejected, (3) after expiry rejected, (4) after revoke rejected.
              Writes demo/demo-results.json + demo/TRANSCRIPT.md.
  pay         Single payment attempt from the session key.
  run-queue   Process a JSON invoice queue, logging each outcome.
  status      Print policy + balances.

Config (env):
  RPC_URL            default http://127.0.0.1:8545 (anvil)
  VAULT_ADDRESS      deployed SpendGuardVault
  TOKEN_ADDRESS      ERC-20 the vault pays out
  PRINCIPAL_KEY_FILE JSON {"privateKey": "0x..."} — demo/setup only
  PRINCIPAL_PK       alternative to PRINCIPAL_KEY_FILE (local anvil only)
  SESSION_KEY_FILE   default keys/session-key.json
  EXPLORER_URL       e.g. https://explorer-test.qday.info ("" = no links)
  PAYEE_ADDRESS      demo payee (default: stored/generated keys/payee.json)

Amounts on the CLI are human units (e.g. 40.5); conversion uses the token's
on-chain decimals().
"""

import argparse
import json
import os
import sys
import time

from web3 import Web3
from web3.exceptions import ContractLogicError

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Typed policy errors of SpendGuardVault (all parameterless) → friendly text.
ERROR_TEXT = {
    "NotPrincipal": "caller is not the principal",
    "ZeroAddress": "zero address",
    "ZeroAmount": "amount is zero",
    "ZeroCap": "cap is zero",
    "PolicyNotActive": "no active policy for this session key",
    "KeyRevoked": "session key was revoked by the principal",
    "PolicyExpired": "session policy has expired",
    "PayeeNotAllowed": "payee is not on the allowlist",
    "AbovePerTxCap": "amount exceeds the per-transaction cap",
    "AboveDailyCap": "amount exceeds the remaining daily cap",
    "InsufficientVaultBalance": "vault balance is insufficient",
    "TransferFailed": "token transfer failed",
}


def _hex(tx_hash):
    h = tx_hash.hex()
    return h if h.startswith("0x") else "0x" + h


def load_abi(contract, artifact):
    path = os.path.join(ROOT, "out", artifact, f"{contract}.json")
    with open(path) as f:
        return json.load(f)["abi"]


def load_key_file(path):
    with open(path) as f:
        data = json.load(f)
    return data["privateKey"]


def error_name_from_exception(exc):
    """Extract the 4-byte selector from a web3 revert exception and map it."""
    raw = ""
    # web3 v7/v8: ContractLogicError message often embeds the hex data.
    text = str(exc)
    for token in text.replace("'", " ").replace('"', " ").split():
        if token.startswith("0x") and len(token) >= 10:
            raw = token
            break
    if not raw and exc.args and isinstance(exc.args[0], dict):
        raw = exc.args[0].get("data", "") or ""
    if raw.startswith("0x") and len(raw) >= 10:
        selector = raw[:10].lower()
        for name in ERROR_TEXT:
            sel = Web3.keccak(text=f"{name}()")[:4].hex()
            if selector == "0x" + sel:
                return name
    return None


class SpendGuard:
    def __init__(self):
        self.rpc = os.environ.get("RPC_URL", "http://127.0.0.1:8545")
        self.w3 = Web3(Web3.HTTPProvider(self.rpc))
        if not self.w3.is_connected():
            raise SystemExit(f"cannot connect to RPC {self.rpc}")
        self.chain_id = self.w3.eth.chain_id
        self.explorer = os.environ.get("EXPLORER_URL", "").rstrip("/")

        vault_addr = os.environ["VAULT_ADDRESS"]
        token_addr = os.environ["TOKEN_ADDRESS"]
        self.vault = self.w3.eth.contract(
            address=Web3.to_checksum_address(vault_addr),
            abi=load_abi("SpendGuardVault", "SpendGuardVault.sol"),
        )
        self.token = self.w3.eth.contract(
            address=Web3.to_checksum_address(token_addr),
            abi=load_abi("MockERC20", "MockERC20.sol"),
        )
        self.decimals = self.token.functions.decimals().call()

        session_file = os.environ.get(
            "SESSION_KEY_FILE", os.path.join(ROOT, "keys", "session-key.json")
        )
        self.session_pk = load_key_file(session_file)
        self.session = self.w3.eth.account.from_key(self.session_pk)

        self.principal = None
        self.principal_pk = None
        if os.environ.get("PRINCIPAL_KEY_FILE"):
            self.principal_pk = load_key_file(os.environ["PRINCIPAL_KEY_FILE"])
        elif os.environ.get("PRINCIPAL_PK"):
            self.principal_pk = os.environ["PRINCIPAL_PK"]
        if self.principal_pk:
            self.principal = self.w3.eth.account.from_key(self.principal_pk)

    # ── primitives ───────────────────────────────────────────────────────────

    def units(self, human):
        return int(round(float(human) * (10**self.decimals)))

    def human(self, base):
        return base / (10**self.decimals)

    def tx_link(self, tx_hash):
        return f"{self.explorer}/tx/{tx_hash}" if self.explorer else tx_hash

    def _send(self, acct, pk, fn, gas):
        w3 = self.w3
        tx = fn.build_transaction(
            {
                "from": acct.address,
                "nonce": w3.eth.get_transaction_count(acct.address),
                "gas": gas,
                "gasPrice": w3.eth.gas_price,
                "chainId": self.chain_id,
            }
        )
        signed = w3.eth.account.sign_transaction(tx, pk)
        tx_hash = w3.eth.send_raw_transaction(signed.raw_transaction)
        receipt = w3.eth.wait_for_transaction_receipt(tx_hash, timeout=120)
        return _hex(tx_hash), receipt

    def send_native(self, from_acct, pk, to, amount_wei, gas=21_000):
        w3 = self.w3
        tx = {
            "from": from_acct.address,
            "to": to,
            "value": amount_wei,
            "nonce": w3.eth.get_transaction_count(from_acct.address),
            "gas": gas,
            "gasPrice": w3.eth.gas_price,
            "chainId": self.chain_id,
        }
        signed = w3.eth.account.sign_transaction(tx, pk)
        tx_hash = w3.eth.send_raw_transaction(signed.raw_transaction)
        receipt = w3.eth.wait_for_transaction_receipt(tx_hash, timeout=120)
        return _hex(tx_hash), receipt

    # ── principal actions (setup / lifecycle) ────────────────────────────────

    def _require_principal(self):
        if self.principal is None:
            raise SystemExit("principal key not configured (PRINCIPAL_KEY_FILE / PRINCIPAL_PK)")

    def principal_deposit(self, amount_human):
        self._require_principal()
        amt = self.units(amount_human)
        h1, _ = self._send(
            self.principal,
            self.principal_pk,
            self.token.functions.approve(self.vault.address, amt),
            gas=100_000,
        )
        h2, r2 = self._send(
            self.principal, self.principal_pk, self.vault.functions.deposit(amt), gas=150_000
        )
        return {"approveTx": h1, "depositTx": h2, "status": int(r2.status)}

    def principal_set_policy(self, per_tx, daily, expiry_ts, agent_id=0):
        self._require_principal()
        h, r = self._send(
            self.principal,
            self.principal_pk,
            self.vault.functions.setPolicy(
                self.session.address, self.units(per_tx), self.units(daily), int(expiry_ts), agent_id
            ),
            gas=200_000,
        )
        return {"tx": h, "status": int(r.status)}

    def principal_add_payee(self, payee):
        self._require_principal()
        h, r = self._send(
            self.principal,
            self.principal_pk,
            self.vault.functions.addPayee(self.session.address, payee),
            gas=100_000,
        )
        return {"tx": h, "status": int(r.status)}

    def principal_revoke(self):
        self._require_principal()
        h, r = self._send(
            self.principal,
            self.principal_pk,
            self.vault.functions.revoke(self.session.address),
            gas=80_000,
        )
        return {"tx": h, "status": int(r.status)}

    def ensure_session_gas(self, min_native=0.05):
        """Top up the session key with gas from the principal if it is low."""
        bal = self.w3.eth.get_balance(self.session.address)
        if bal >= self.w3.to_wei(min_native, "ether"):
            return None
        self._require_principal()
        h, r = self.send_native(
            self.principal, self.principal_pk, self.session.address, self.w3.to_wei(0.5, "ether")
        )
        return {"tx": h, "status": int(r.status)}

    # ── agent action: attempt a payment ──────────────────────────────────────

    def attempt_pay(self, to, amount_human):
        """Broadcast a pay() from the session key. Returns a result dict; a
        policy rejection comes back as status 0 with the decoded error name —
        the failed transaction itself is the on-chain rejection receipt."""
        amt = self.units(amount_human)
        result = {"to": to, "amount": float(amount_human), "amountBase": amt}
        try:
            h, receipt = self._send(
                self.session,
                self.session_pk,
                self.vault.functions.pay(Web3.to_checksum_address(to), amt),
                gas=200_000,
            )
            result["txHash"] = h
            result["status"] = int(receipt.status)
        except Exception as exc:  # node refused to broadcast at all
            result["status"] = -1
            result["error"] = error_name_from_exception(exc) or str(exc)[:200]
            return result
        if result["status"] == 0:
            # Replay via eth_call to decode the typed policy error.
            try:
                self.vault.functions.pay(Web3.to_checksum_address(to), amt).call(
                    {"from": self.session.address}
                )
                result["error"] = "UnknownRevert"
            except ContractLogicError as exc:
                result["error"] = error_name_from_exception(exc) or "UnknownRevert"
            except Exception as exc:
                result["error"] = error_name_from_exception(exc) or "UnknownRevert"
        return result

    # ── views ────────────────────────────────────────────────────────────────

    def policy(self):
        p = self.vault.functions.getPolicy(self.session.address).call()
        return {
            "perTxCap": self.human(p[0]),
            "dailyCap": self.human(p[1]),
            "expiry": p[2],
            "agentId": p[3],
            "active": p[4],
            "revoked": p[5],
            "spentToday": self.human(p[6]),
        }

    def balances(self, payee=None):
        out = {
            "vault": self.human(self.vault.functions.balance().call()),
            "sessionNative": float(self.w3.from_wei(self.w3.eth.get_balance(self.session.address), "ether")),
        }
        if payee:
            out["payee"] = self.human(self.token.functions.balanceOf(payee).call())
        return out


def get_payee(sg):
    if os.environ.get("PAYEE_ADDRESS"):
        return Web3.to_checksum_address(os.environ["PAYEE_ADDRESS"])
    path = os.path.join(ROOT, "keys", "payee.json")
    if os.path.exists(path):
        with open(path) as f:
            return json.load(f)["address"]
    addr = sg.w3.eth.account.create().address  # recipient only; no key stored
    with open(path, "w") as f:
        json.dump({"purpose": "SpendGuard demo payee (recipient only)", "address": addr}, f, indent=2)
    return addr


def cmd_status(sg):
    print(json.dumps({"policy": sg.policy(), "balances": sg.balances()}, indent=2))


def cmd_pay(sg, args):
    res = sg.attempt_pay(args.to, args.amount)
    res["explorer"] = sg.tx_link(res["txHash"]) if res.get("txHash") else None
    print(json.dumps(res, indent=2))
    return 0 if res["status"] == 1 else 1


def cmd_run_queue(sg, args):
    with open(args.file) as f:
        invoices = json.load(f)
    outcomes = []
    for inv in invoices:
        res = sg.attempt_pay(inv["payee"], inv["amount"])
        res["memo"] = inv.get("memo", "")
        res["verdict"] = "PAID" if res["status"] == 1 else f"REJECTED ({res.get('error', '?')})"
        outcomes.append(res)
        print(f"[{res['verdict']}] {inv['amount']} -> {inv['payee']}  {res.get('txHash', '')}")
    print(json.dumps({"processed": len(outcomes), "balances": sg.balances()}, indent=2))


def cmd_demo(sg):
    payee = get_payee(sg)
    now = int(time.time())
    expiry = now + 7 * 24 * 3600
    record = {
        "product": "SpendGuard — agent payment vault with scoped session keys",
        "generatedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "network": {"rpc": sg.rpc, "chainId": sg.chain_id, "explorer": sg.explorer or "(local)"},
        "contracts": {"vault": sg.vault.address, "token": sg.token.address},
        "actors": {
            "principal": sg.principal.address if sg.principal else None,
            "sessionKey": sg.session.address,
            "payee": payee,
        },
        "policy": {"perTxCap": 50, "dailyCap": 120, "expiry": expiry, "agentId": 8004},
        "setup": {},
        "flows": [],
    }

    gas = sg.ensure_session_gas()
    if gas:
        record["setup"]["sessionGasTopUp"] = gas
    record["setup"]["deposit"] = sg.principal_deposit(500)
    record["setup"]["setPolicy"] = sg.principal_set_policy(50, 120, expiry, agent_id=8004)
    record["setup"]["addPayee"] = sg.principal_add_payee(payee)

    def flow(name, action_desc, fn, expect_success, expect_error=None):
        res = fn()
        entry = {
            "flow": name,
            "action": action_desc,
            "expected": "SUCCESS" if expect_success else f"REJECTED ({expect_error})",
            "txHash": res.get("txHash"),
            "status": res.get("status"),
            "error": res.get("error"),
            "explorer": sg.tx_link(res["txHash"]) if res.get("txHash") else None,
        }
        ok = (res.get("status") == 1) if expect_success else (res.get("status") == 0 and res.get("error") == expect_error)
        entry["verdict"] = "MATCH" if ok else "MISMATCH"
        record["flows"].append(entry)
        print(f"[{entry['verdict']}] {name}: {action_desc} -> status={res.get('status')} error={res.get('error')} tx={res.get('txHash')}")

    flow("1-normal-payment", "agent pays 40 tUSD8 (within caps, allowlisted payee)",
         lambda: sg.attempt_pay(payee, 40), True)
    flow("2-above-per-tx-cap", "agent pays 60 tUSD8 (per-tx cap is 50)",
         lambda: sg.attempt_pay(payee, 60), False, "AbovePerTxCap")

    sg.principal_set_policy(50, 120, now - 60, agent_id=8004)  # expired policy
    flow("3-after-expiry", "agent pays 10 tUSD8 after the policy expiry",
         lambda: sg.attempt_pay(payee, 10), False, "PolicyExpired")
    sg.principal_set_policy(50, 120, expiry, agent_id=8004)  # restore valid policy

    record["setup"]["revoke"] = sg.principal_revoke()
    flow("4-after-revoke", "agent pays 10 tUSD8 after the principal revoked the key",
         lambda: sg.attempt_pay(payee, 10), False, "KeyRevoked")

    record["finalState"] = {"policy": sg.policy(), "balances": sg.balances(payee)}
    record["allFlowsMatch"] = all(f["verdict"] == "MATCH" for f in record["flows"])

    demo_dir = os.path.join(ROOT, "demo")
    os.makedirs(demo_dir, exist_ok=True)
    with open(os.path.join(demo_dir, "demo-results.json"), "w") as f:
        json.dump(record, f, indent=2)
    write_transcript(record, os.path.join(demo_dir, "TRANSCRIPT.md"))
    print(json.dumps({"allFlowsMatch": record["allFlowsMatch"],
                      "finalState": record["finalState"]}, indent=2))
    return 0 if record["allFlowsMatch"] else 1


def write_transcript(r, path):
    lines = [
        "# SpendGuard — demo transcript",
        "",
        f"- Network: chain {r['network']['chainId']} · RPC `{r['network']['rpc']}` · explorer: {r['network']['explorer']}",
        f"- Vault: `{r['contracts']['vault']}` · Token: `{r['contracts']['token']}`",
        f"- Principal: `{r['actors']['principal']}` · Session key (agent): `{r['actors']['sessionKey']}` · Payee: `{r['actors']['payee']}`",
        f"- Policy: per-tx cap {r['policy']['perTxCap']} · daily cap {r['policy']['dailyCap']} · "
        f"expiry {r['policy']['expiry']} · ERC-8004 agent id {r['policy']['agentId']}",
        "",
        "| # | Flow | Expected | Tx | Result |",
        "|---|------|----------|----|--------|",
    ]
    for f in r["flows"]:
        tx = f["explorer"] or "—"
        result = "settled" if f["status"] == 1 else f"rejected on-chain ({f['error']})"
        lines.append(f"| {f['flow']} | {f['action']} | {f['expected']} | {tx} | {result} — {f['verdict']} |")
    fs = r["finalState"]
    lines += [
        "",
        f"Final state: vault balance {fs['balances']['vault']} · payee received {fs['balances'].get('payee')} · "
        f"session spentToday {fs['policy']['spentToday']} · policy revoked = {fs['policy']['revoked']}",
        "",
        f"All flows matched expectation: **{r['allFlowsMatch']}**",
    ]
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")


def main():
    ap = argparse.ArgumentParser(description="SpendGuard agent runner")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("demo")
    sub.add_parser("status")
    p = sub.add_parser("pay")
    p.add_argument("--to", required=True)
    p.add_argument("--amount", required=True, type=float)
    q = sub.add_parser("run-queue")
    q.add_argument("--file", required=True)
    args = ap.parse_args()

    sg = SpendGuard()
    if args.cmd == "demo":
        return cmd_demo(sg)
    if args.cmd == "status":
        cmd_status(sg)
        return 0
    if args.cmd == "pay":
        return cmd_pay(sg, args)
    if args.cmd == "run-queue":
        cmd_run_queue(sg, args)
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())
