# SpendGuard — demo transcript

- Network: chain 31337 · RPC `http://127.0.0.1:8545` · explorer: (local)
- Vault: `0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512` · Token: `0x5FbDB2315678afecb367f032d93F642f64180aa3`
- Principal: `0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266` · Session key (agent): `0x7331CB16Ee9D966b5faBCDfbC728c56c2E407FEF` · Payee: `0x5458DF6a82300678817DC737e543115Ee7e5CC31`
- Policy: per-tx cap 50 · daily cap 120 · expiry 1795975610 · ERC-8004 agent id 8004

| # | Flow | Expected | Tx | Result |
|---|------|----------|----|--------|
| 1-normal-payment | agent pays 40 tUSD8 (within caps, allowlisted payee) | SUCCESS | 0xffe702aafe686ccee8382cdc933a05b5c889a0c23528d650bf3b14e1db6bac65 | settled — MATCH |
| 2-above-per-tx-cap | agent pays 60 tUSD8 (per-tx cap is 50) | REJECTED (AbovePerTxCap) | 0xa27eb5cf475205c0a291a72b5210244aa978476c72b5521336c3d3c6af88eeef | rejected on-chain (AbovePerTxCap) — MATCH |
| 3-after-expiry | agent pays 10 tUSD8 after the policy expiry | REJECTED (PolicyExpired) | 0x136ff8434544faca90954e2e8b42c129e68277bf461ca3c0041cf827f2a7d488 | rejected on-chain (PolicyExpired) — MATCH |
| 4-after-revoke | agent pays 10 tUSD8 after the principal revoked the key | REJECTED (KeyRevoked) | 0xc167ff2b2e868d1c6544868ac6cd5bf392a0d61a3de38947998b066df487e5ae | rejected on-chain (KeyRevoked) — MATCH |

Final state: vault balance 460.0 · payee received 40.0 · session spentToday 0.0 · policy revoked = True

All flows matched expectation: **True**
