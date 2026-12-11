# SpendGuard — STATUS (dibangun 23 Nov 2026)

Entri **Aevum Builder Challenge #1** (DoraHacks @cindylivia, deadline submisi
11 Des 2026 08:00 UTC, pool $1.500 USDT 800/500/200). Rencana:
`~/workspace/research_notes/dorahacks-sweep-20261123.md`. **Submisi dikejar
11 Des 2026 sebelum 15:00 WIB** (repo publik + BUIDL); deploy on-chain tetap
gas-blocked (faucet paused/kosong sepanjang jendela build — `faucet-watch.md`),
dinyatakan jujur di submisi, tanpa fabrikasi tx.

## Status ringkas
- **Build: SELESAI lokal.** Kontrak + 37 tes Foundry (semua PASS) + agent
  runner Python + demo lokal 4-flow (semua MATCH) + smoke test antrean invoice.
- **Deploy Aevum: TERTUNDA satu langkah eksternal** — gas. Kedua script deploy
  LOLOS simulasi live-state di Aevum; belum ada yang di-broadcast (nonce
  deployer masih 0). Langkah tersisa persis tertulis di bawah.
- $0 uang asli keluar; testnet/lokal saja; tanpa akun baru; tanpa posting sosial.

## Produk
`SpendGuardVault.sol` — vault pembayaran agent: principal setor tUSD8, agent
memakai **session key** berprivilege sempit untuk `pay()` di bawah kebijakan
on-chain: cap per-tx + cap harian (jendela hari UTC) + expiry + allowlist
penerima per-kunci, **revocation instan**, rotasi kunci, banyak kunci per vault
dengan cap independen, slot identitas **ERC-8004** (registry address +
agentId per policy), event untuk semua perubahan state (audit trail), error
typed untuk setiap penolakan (transaksi gagal = struk penolakan on-chain).

## Bukti
- **Tes:** `forge test` → **37 passed, 0 failed** (jalur sukses + SEMUA jalur
  penolakan: di atas cap per-tx, di atas cap harian, setelah expiry + batas
  detik expiry persis, penerima di luar allowlist, penerima dihapus, setelah
  revoke, bukan session key, jumlah 0, saldo vault kurang; reset jendela
  harian; revoke→otorisasi ulang; rotasi; independensi dua kunci; fuzz).
- **Demo lokal (anvil 31337)** — `demo/demo-results.json` + `demo/TRANSCRIPT.md`:
  vault `0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512`, token mock
  `0x5FbDB2315678afecb367f032d93F642f64180aa3`, session key
  `0x7331CB16Ee9D966b5faBCDfbC728c56c2E407FEF`, payee
  `0x5458DF6a82300678817DC737e543115Ee7e5CC31`. Policy 50/tx, 120/hari,
  expiry +7 hari, agentId 8004; deposit 500.
  1. Bayar 40 → settle, tx `0xffe702aafe686ccee8382cdc933a05b5c889a0c23528d650bf3b14e1db6bac65`
  2. Bayar 60 → revert `AbovePerTxCap`, tx `0xa27eb5cf475205c0a291a72b5210244aa978476c72b5521336c3d3c6af88eeef`
  3. Bayar 10 setelah expiry → revert `PolicyExpired`, tx `0x136ff8434544faca90954e2e8b42c129e68277bf461ca3c0041cf827f2a7d488`
  4. Bayar 10 setelah revoke → revert `KeyRevoked`, tx `0xc167ff2b2e868d1c6544868ac6cd5bf392a0d61a3de38947998b066df487e5ae`
  Keadaan akhir: vault 460, payee +40 — konsisten.
- **Queue smoke test** (`demo/queue-smoke.log`): invoice 25 PAID, 5 REJECTED
  (`PayeeNotAllowed`), 45 PAID; vault 500→430.
- **Simulasi deploy Aevum (live state, tanpa broadcast):** DeploySpendGuard
  (tUSD8 asli) SIMULATION COMPLETE; DeployMockStack SIMULATION COMPLETE.
  Alamat hasil simulasi dari nonce 0 (BUKAN alamat deploy): vault utama
  `0x4CA4E457EDF1AC3aBB47f8Bf60C6D5B4367Aaa41`.
- **Git:** commit lokal `5437aeb` (88 berkas; keys/ + .venv/ tidak ikut —
  terverifikasi via `git ls-files`).

## Blocker deploy — SATU langkah tersisa (persis)
Wallet deployer khusus testnet `0x302E7AFeacdB18Ac245f2676802C7E591F019EE1`
saldo **0 tQDAY** (cek live 23 Nov 2026, block 3.852.248, nonce 0):
- Faucet resmi `0xE5074CBbd046AFb491EB8692abD6cF7ECCC6dEE5`: `paused()=true`,
  saldo 0 tQDAY (terverifikasi on-chain hari ini) → klaim apa pun revert.
- FAQ faucet resmi mensyaratkan penerima memegang dana mainnet
  (±0,0001 ETH / 1 USDT / 1 USDC di Ethereum mainnet) — wallet testnet bersih
  tidak memenuhinya dan mendanainya = uang asli (dilarang).
- Faucet pihak ketiga (zalalena) tergerbang Turnstile — jalur browser,
  sudah dicoba induk 18–22 Nov, gagal dari browser cloud.

**Unblock (siapa pun terpenuhi):** (a) faucet resmi di-unpause + terisi →
klaim ke wallet di atas; (b) transfer tQDAY berapa pun ke wallet di atas;
(c) klaim zalalena berhasil lewat browser manusia. Setelah itu jalankan
blok perintah di README bagian "Aevum testnet deployment" (deploy mock stack
+ deploy utama → verifikasi Blockscout → demo 4-flow di Aevum → tempel tx
hash ke README/STATUS). Estimasi gas deploy ≈ 1,2–1,9 jt gas — sangat kecil.

## Catatan desain/keputusan
- Error event tabrakan nama: error `PolicyRevoked` diganti nama `KeyRevoked`
  (event `PolicyRevoked` dipertahankan untuk audit trail).
- tUSD8 asli tidak bisa diperoleh publik (minter permissioned — temuan
  fase sebelumnya, masih berlaku) → demo terdanai memakai MockERC20 berlabel
  jelas yang di-deploy di Aevum sendiri; vault token-agnostic, script utama
  tetap mengarah ke tUSD8 asli.
- ERC-8004: belum ada alamat registry yang terpublikasi untuk Aevum dan
  starter kit tergerbang Discord → vault membawa slot registry + agentId;
  tidak ada alamat registry yang difabrikasi.
- Video demo <3 menit BELUM direkam (menunggu deploy testnet agar rekaman
  memakai tx explorer asli; transkrip lokal siap jadi naskah).

## Sisa menuju submisi (untuk induk)
1. Unblock gas (di atas) → deploy + verifikasi + demo di Aevum (±30 menit).
2. Rekam video demo <3 menit dari alur + explorer.
3. Push repo ke GitHub publik (kustantograndius) — repo lokal sudah rapi.
4. Submit BUIDL di DoraHacks sebelum 11 Des 2026 08:00 UTC.

## Percobaan submisi 11 Des 2026 ±11:00 WIB (subagent, kerja diam)
- Repo lokal siap push: HEAD `35c640e` (90 file; `git ls-files` bersih —
  keys/, .venv/, .env tidak ter-track; STATUS.md + faucet-watch.md kini
  ikut ter-commit; README status diperbarui ke 11 Des + rujukan
  faucet-watch.md). Arsip cadangan: `aevum-spendguard-repo.zip`.
- **Push GitHub dari VM GAGAL jalur non-browser:** SSH git tertutup proxy
  egress (CONNECT ssh.github.com:443 reset/closed, 4x coba); `gh` tidak
  login; tidak ada token GitHub di VM; repo `kustantograndius/aevum-spendguard`
  belum ada. Kredensial GitHub hanya di Secure Vault (jalur browser).
- **Submit BUIDL DoraHacks = form web login @cindylivia** — subagent generik
  tidak bisa browser. Paket siap tempel: `SUBMISSION-PACKAGE.md` (judul,
  deskripsi jujur soal faucet, link demo) untuk agen browser induk sebelum
  15:00 WIB: buat repo publik + unggah isi repo → submit BUIDL qday →
  verifikasi BUIDL muncul → catat link di sini + ~/memory/2026-12-11.md.
- Belum ada repo publik / BUIDL terverifikasi dari run ini; tanpa pesan ke
  Tian; $0 keluar.
