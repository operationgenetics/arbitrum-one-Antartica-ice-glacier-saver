# Obscura Antarctica Ice Glacier Saver DAO (Arbitrum One)

Production-ready Solidity project for the Obscura ($OBS) Antarctica ice-protection DAO/vault.

## Deployment (no inputs)

- **Contract to deploy:** `src/ObscuraAntarcticaDAO.sol` (`ObscuraAntarcticaDAO`)
- **Constructor args:** none
- **Deploy script inputs:** none
- **Deployment method:** select the contract file path and sign with MetaMask / WalletConnect on Arbitrum One.

No env vars, no constructor parameters, no manual address entry at deploy time.

## Hardcoded on-chain addresses

| Role | Address |
|---|---|
| OBS token (vault asset, connected) | `0x57f77AeD5605Be539C055A56fB267D38d794Ec4A` |
| PQC WOTS verifier | `0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588` |
| Robot/Admin (only updater) | `0xaF570ce3b32D765b1236635B0f541a7487A1fB8e` |
| DAI (Arbitrum One, bonding curve asset) | `0xDA10009cBd5D07dd0CeCc66161FC93D7c9000da1` |

> Note: OBS token (`$OBS`, 18 decimals, Arbitrum One) is hardcoded to `0x57f77AeD5605Be539C055A56fB267D38d794Ec4A`.

## What the contract enforces (on-chain)

### Hybrid security
- **Native Arbitrum/EVM security:** only robot/MCU setup actions require `msg.sender == ROBOT_ADMIN` (`0xaF570...`). Proposal creation/voting is decentralized (no admin gate, no membership).
- **PQC security:** fund releases require a robot PQC signature verified on-chain by the PQC WOTS verifier against the stored robot public key.
- **Biometric privacy:** biometric templates are **never** stored on-chain. Only the robot PQC public key + hardware/MCU attestation hash are stored on-chain. Biometrics remain on the MCU attached to the Roomie humanoid robot.

### Robot setup / update / irreversible immutability
- `setupRoomieRobotAndLock(bytes pqcPublicKey, bytes32 robotHardwareId, bytes32 mcuAttestationHash)` — callable by `ROBOT_ADMIN` immediately after deployment (and usable for updates while updatable).
- `updateRobotInfo(bytes pqcPublicKey, bytes32 robotHardwareId, bytes32 mcuAttestationHash)` — callable by `ROBOT_ADMIN` to update robot/MCU public key info when hardware is received (while updatable).
- `revokeUpdatePermission()` — callable by `ROBOT_ADMIN`, **irreversible**. After this, robot config updates are permanently disabled (immutable).

### Vault + bonding curve unlock
- `depositOBS(uint256 amount)` — anyone can deposit OBS into the DAO vault.
- `contributeDAI(uint256 amount)` — records DAI contributions toward the bonding curve.
- **Unlock condition:** vault unlocks only when total DAI raised reaches **5,000,000,000 DAI** (`5_000_000_000e18`).
- OBS funds can only be released by robot-authorized, governance-passed, rule-compliant executions after unlock.

### Governance (monthly expiring LP)
- **100 LP** issued per monthly epoch (30-day epoch), per address (no membership gate; participation is via on-chain actions).
- LP **expires at epoch end if unused** (unused balance does not carry over).
- **50 LP** required to create a proposal (open to any wallet; not admin-gated).
- **1 LP = 1 vote** (weighted by LP amount spent).
- Voting period: 7 days. Minimum quorum: 50 LP.

### Robot-enforced spend rules (hardcoded)
- Funds are released only for hardcoded defensive Antarctica missions:
  1. Protect Antarctic ice from warm ocean water.
  2. Protect large ice/glacier spots with defensive science from nuclear-blast/radiation/thermal-shock effects (**defensive protection only; no weaponization**).
  3. Cloud quantum computing sims by robots to help the project succeed.
- Robot authorization is required for every fund release (`executeProposalWithRobotAuth`).
- **One robot authorization every 2 months** (`60 days`) — mathematical timeout.
- Per-project tranche timeouts enforce paced releases until project completion.
- Proposals must pass governance before robot-authorized execution.

## Deploy with WalletConnect (Node script)

```bash
npm install
forge build
WC_PROJECT_ID=<your_reown_project_id> node deploy.js
```

Scan the QR code in MetaMask (Arbitrum One / chain 42161) and approve. The script uses the Foundry artifact at `out/ObscuraAntarcticaDAO.sol/ObscuraAntarcticaDAO.json` and deploys with **no constructor args**.

## Post-deploy operator flow (MetaMask/WalletConnect)

1. Deploy `ObscuraAntarcticaDAO.sol` (no args).
2. From `ROBOT_ADMIN` (`0xaF570ce3b32D765b1236635B0f541a7487A1fB8e`), call `setupRoomieRobotAndLock(pqcPublicKey, robotHardwareId, mcuAttestationHash)` immediately after deploy (placeholder values are fine until hardware arrives).
3. When Roomie robot + MCU hardware is received, call `updateRobotInfo(pqcPublicKey, robotHardwareId, mcuAttestationHash)` from `ROBOT_ADMIN` with the real robot PQC public key (biometrics remain on MCU only).
4. Verify `verifyRobotSignature(...)` / proposal execution flow as expected.
5. Call `revokeUpdatePermission()` from `ROBOT_ADMIN` to make configuration immutable forever (irreversible).

## Build / test

```bash
# Foundry
forge build
forge test -vv

# Remix (no Foundry needed)
# 1. Open src/ObscuraAntarcticaDAO.sol
# 2. Compile with Solidity 0.8.24
# 3. Deploy on Arbitrum One (no constructor args)
# 4. Sign with MetaMask / WalletConnect
```

## Production-hardening notes

- **Verifier compatibility (critical before revoke):** `revokeUpdatePermission()` is irreversible and requires robot config to be set. The configured PqchotsVerifier (`0x5158443984BC23AAEdcc920Ee39e3f2fEA1E4588`, Arbitrum One) was probed on-chain (bytecode/disasm): selector `0x524575e3` accepts `(uint256[],uint256,uint256[])` (ABI-equivalent to WOTS-style words) and returns a status code (`OK()=0`, `0xba9276b9=1`, `ERR_MERKLE()=2`). The DAO tries named bool verifiers, then raw `0x524575e3` with uint256[]/bytes encodings and both arg orders, accepting only status `0`. Before revoking, confirm a known-good robot signature returns `true` via `verifyRobotSignature(digest, sig)` on-chain (or on an Arbitrum fork) because the verifier ABI/source is not publicly verified.
- **Paced releases:** proposal amount is capped to `projectBudget / trancheCount` and execution enforces the same cap + 2-month auth window + per-tranche timeout.
- **Foreign token rescue:** `rescueForeignToken` (admin-only, only while updatable) can recover mistaken non-OBS/non-DAI tokens. OBS/DAI mission vault assets cannot be rescued by this function.
- **Accounting:** `syncBondingCurveUnlock()` reconciles observed DAI balance and unlocks when target is met.

## Important limits (honest)

- On-chain code enforces **fund custody, signatures, timelocks, voting rules, and release gates**. It cannot physically force robots to complete real-world work; physical execution is an off-chain operational control that must be paired with robot/MCU authorization.
- Governance LP is per-address epoch allowance as specified (not Sybil-resistant staking). The robot PQC signature + on-chain rules remain the fund-release gate.
- Monthly LP uses a fixed 30-day epoch (`30 days`) for deterministic on-chain expiry.
- The project is designed for defensive, humanity-safe Antarctic ice protection only.
