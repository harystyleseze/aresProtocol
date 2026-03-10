# ARES Protocol — Security Analysis

## Threat Model

The protocol protects a treasury of ERC-20 tokens and ETH. The primary threats are:

1. An attacker draining the treasury without authorization.
2. An attacker replaying a legitimate transaction to double-spend.
3. An attacker bypassing the time delay to execute proposals immediately.
4. An attacker claiming rewards more than once.
5. An attacker using a flash loan to temporarily meet governance thresholds.
6. An attacker exploiting reentrancy to drain funds mid-execution.
7. An attacker forging or recycling a signature to propose on behalf of someone else.

Each of these is addressed by a specific mechanism described below.


## Defence Mechanisms

### 1. Reentrancy — `TimelockExecutor`, `AresTreasury`, `RewardDistributor`

All three contracts that make external calls use a `uint256 _lock` reentrancy guard:

```solidity
modifier nonReentrant() {
    require(_lock == 0, "...: reentrant");
    _lock = 1;
    _;
    _lock = 0;
}
```

In `TimelockExecutor.execute`, state is updated (`op.executed = true`, `opHashExecuted[opHash] = true`) before any call to `AresTreasury`. If a `receive()` callback on a malicious target attempts to call `execute` again with the same `queueId`, the inner call hits `TimelockExecutor: reentrant`. If it uses a different `queueId`, the `AresTreasury` nonReentrant lock blocks the second `executeCall` before funds can leave.

In `RewardDistributor.claim`, the bitmap bit is set before calling `executeTransfer`. A reentrant claim on the same index is rejected by `isClaimed` before it reaches the nonReentrant check.


### 2. Signature Replay — `ProposalManager`

Four independent layers prevent a captured signature from being reused:

| Layer | Mechanism |
|-------|-----------|
| Per-signer nonce | `nonces[msg.sender]++` at propose time; each signature commits to the current nonce |
| Digest bitmap | `digestUsed[digest] = true` stored immediately; reuse of the exact same digest is rejected regardless of nonce state |
| Deadline | `require(block.timestamp <= deadline)` at propose time; old signatures cannot be submitted after expiry |
| Chain + contract binding | `DOMAIN_SEPARATOR` encodes `block.chainid` and `address(this)`; signatures are invalid on other chains or after a contract migration |

The `digestUsed` check exists specifically to guard against the case where `vm.store` (or a bug) resets a nonce: even with nonce reset to 0, the digest is already marked used.


### 3. Signature Malleability — `SignatureLib`

For any ECDSA signature `(r, s, v)`, flipping `s` to `N - s` and toggling `v` produces a second valid signature over the same message. This is rejected explicitly:

```solidity
if (uint256(s) > SECP256K1_N / 2) return address(0);
```

Only low-s signatures are accepted. This means each `(digest, signer)` pair has exactly one valid signature representation in the protocol.


### 4. Double-Claim — `RewardDistributor`

Each index within an epoch maps to one bit in a packed `uint256` bitmap. Before calling `executeTransfer`, the bit is set:

```solidity
_setBit(epoch, index);   // CEI: set BEFORE transfer
IAresTreasury(treasury).executeTransfer(...);
```

A second `claim` call for the same `(epoch, index)` hits `isClaimed` first and reverts with "already claimed". The nonReentrant lock is a second-line defence.


### 5. Proposal Replay — `TimelockExecutor`

Two mechanisms prevent the same proposal content from executing twice:

- `op.executed` flag on the specific `queueId` struct.
- `opHashExecuted[opHash]` persists in storage permanently. The `opHash` is derived from the full proposal content (type, target, to, value, data hash, nonce). Even if a new `queueId` were somehow produced for the same content, this check would block execution.

Both are set before any external call (CEI).


### 6. Unauthorised Treasury Access — `AresTreasury`

```solidity
modifier onlyAuthorized() {
    require(
        msg.sender == timelockExecutor || msg.sender == rewardDistributor,
        "AresTreasury: not authorized"
    );
    _;
}
```

Only two addresses can call `executeTransfer` or `executeCall`. These are set once via `configure()` and cannot be changed. Anyone calling directly — including the owner — is rejected.


### 7. Timelock Bypass — `TimelockExecutor`

```solidity
require(block.timestamp >= op.readyAt, "TimelockExecutor: too early");
require(block.timestamp < op.readyAt + GRACE_PERIOD, "TimelockExecutor: expired");
```

`readyAt = block.timestamp + minDelay` at queue time. Execution before the delay elapses is rejected. The 14-day `GRACE_PERIOD` upper bound ensures that abandoned operations cannot be executed arbitrarily far in the future.


### 8. Treasury Drain — `GovernanceGuard`

`AresTreasury.executeTransfer` calls `checkSpendingLimit` before every transfer:

```solidity
uint256 windowStart = (block.timestamp / spendingWindow) * spendingWindow;
uint256 alreadySpent = _windowSpent[token][windowStart];
require(alreadySpent + amount <= cap, "GovernanceGuard: spending cap exceeded");
```

If a per-token cap is set, total outflows for that token within the current time window cannot exceed it. The window resets automatically each period without any explicit action. This limits the blast radius of a compromised timelock or proposer key.


### 9. Flash-Loan Governance Attack — `ProposalManager`

At proposal time, `ProposalManager` reads `balanceOf(proposer)` from the governance token and passes it to `GovernanceGuard.checkProposal`. Flash loans must be repaid within the same transaction. Because the balance check and the loan repayment are in the same atomic block, any borrowed balance has already been returned by the time the check would succeed — meaning flash loans cannot be used to clear the `minProposerBalance` threshold.


### 10. Griefing via Spam Proposals — `GovernanceGuard`

`minProposerBalance` requires proposers to hold a meaningful amount of governance tokens. This imposes an economic cost on spam proposals and limits who can enter the proposal pipeline.


### 11. Cross-Chain Replay

The EIP-712 domain separator encodes both `block.chainid` and `address(this)`:

```solidity
DOMAIN_SEPARATOR = keccak256(abi.encode(
    DOMAIN_TYPEHASH,
    keccak256("AresProtocol"),
    keccak256("1"),
    block.chainid,
    // ProposalManager address
    address(this)   
));
```

A signature valid on one chain or one deployment of the contract is invalid everywhere else.

---

## What Is Not In Scope

- **Timelock admin key compromise.** If the admin key is stolen, the attacker can cancel queued proposals and set token caps to zero. Fund extraction still requires constructing a valid proposal and waiting `minDelay`. Multisig admin is the recommended operational control.
- **Governance token price manipulation.** The balance check is a snapshot at proposal time, not a time-weighted average. Sustained acquisition of governance tokens is required to meet the `minProposerBalance` threshold.
- **Malicious epoch roots.** If admin sets a fraudulent Merkle root, incorrect reward distributions follow. Admin key security and off-chain root verification are expected controls.
- **ERC-20 token contract bugs.** `_safeTransfer` handles non-reverting tokens but assumes the token contract itself is not malicious (e.g. re-entrant on transfer). The nonReentrant lock on `AresTreasury` mitigates this partially.

---

## Invariants

The following invariants must hold at all times:

1. No ERC-20 token can leave the treasury without passing through `onlyAuthorized` + `nonReentrant` + `checkSpendingLimit`.
2. No ETH can leave the treasury except via `executeCall` on the same access path.
3. A given `(digest)` can only produce one accepted proposal, ever.
4. A given `(epoch, index)` pair can only be claimed once.
5. A given `opHash` can only be executed once.
6. Any `queueId` can only transition `executed: false → true` once.
7. `configure()` can only be called once on `AresTreasury`; all one-time setters can only be called once.

> After creating the first draft of this security document, I gave it to AI to improve readability. So AI assisted here!