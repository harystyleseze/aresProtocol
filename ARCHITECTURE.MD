# ARES Protocol Architecture

## Brief Intro

ARES is a modular onchain governance and asset (treasury) management protocol. It allows proposal to sign EIP-712 message before moving funds. In the proposal lifecycle, there is a time-delay queue and the treasury only accepts calls from two pre-configured addresses. The core idea is that if one credentialed actor proposes, the entire blockchain watches for 2 days, spending caps limit worst-case damage


> Since we are allowed to use, "Documentation, research papers, EIPs, cryptography references", I had to do some research and will incorporate some of the findings on this architecture document and also include some advanced concepts learned from our last session with Sir, Timidan. This is just a caveat regarding my train of thoughts when coming up with this architecture design. As a result, some assumptions were made. Also, some part of this project were assisted by AI. I usually add a note on areas were AI assisted with.


## Component Structure

- ProposalManager: can propose, commit and cancel proposals
- TimelockExecutor: executes queue or commited proposals
- AresTreasury: stores/tracks ERC-20 tokens and ETH


## Assumptions

To keep the scope organised and defined, we ensure the following assumptions:

- Ares manages two assets: ERC-20 and Ether.
- Treasury only accepts calls from two pre-configured addresses
- The mint function is restricted to a single minter who is set at construction (constructor)
- Ares do not support burn, there is no burn
- Proposal moves from pending to queue then to commit and finally to executed, however, it can move from pending to cancel callable by admin or `proposalManager`
- The admin can cancel malicious operations during this window. No flash loan, no front-run, no trick can compress it.
- Every queue must have a unique ID and uses `queueId = keccak256(proposalId ++ opHash ++ block.timestamp)`
- We will allow 14 days grace period, after which staled ops cant be executed anymore 
- We compute `readyAt = block.timestamp + minDelay`. Admin or deployer can set `minDelay` period, `readyAt = block.timestamp + minDelay`
- Proposer must sign proposals and must hold `>= minProposerBalance` governance tokens at propose time
- Participants path must have signature, propose, commit and wait for the minDelay before executing proposals
- Proposal transactions in queue have a minDelay to be open which allows to be executed or a minDelay and a 14 days time window for the transaction to expire.

## Flow

>I used AI to generate this flowchat in markdown - just this part.

```
                ┌─────────────────────┐
                │   ProposalManager   │  ← propose(), commit(), cancel()
                │  (EIP-712 + nonces) │
                └────────┬────────────┘
                         │ queue(proposalId, opHash)
                         ▼
                ┌─────────────────────┐
                │  TimelockExecutor   │  ← execute(queueId)
                │  (delay + CEI lock) │
                └────────┬────────────┘
                         │ executeTransfer() or executeCall()
                         ▼
                ┌─────────────────────┐       ┌──────────────────────┐
                │    AresTreasury     │ ◄──── │  RewardDistributor   │
                │  (ERC-20 + ETH out) │       │  (Merkle claims)     │
                └────────┬────────────┘       └──────────────────────┘
                         │ checkSpendingLimit() / recordSpend()
                         ▼
                ┌─────────────────────┐
                │  GovernanceGuard    │
                │  (rolling window)   │
                └─────────────────────┘
```

## Contracts

### `AresToken` — `src/core/AresToken.sol`

A minimal ERC-20 token implemented from scratch, conforming to the full EIP-20 standard (`IERC20`). It is used as the governance token (balance checked at proposal time) and as the reward token in test epochs.

State: `balanceOf`, `allowance`, `totalSupply`, `minter`.


### `AresTreasury` — `src/core/AresTreasury.sol`

The protocol's central vault. It holds both ERC-20 tokens and ETH (via `receive()`).

Two outbound paths:

- `executeTransfer(token, recipient, amount)` — calls `IERC20.transfer` on the token contract and before transferring it should consults `GovernanceGuard` to check and record the spend.

- `executeCall(target, data, value)` — forwards an arbitrary call with an ETH value. Used for ETH exits and general contract interaction.

The two functions will be gated with `onlyAuthorized` (only `timelockExecutor` or `rewardDistributor` may call them) and `nonReentrant` (a simple `_lock` uint256).

Configuration is one-time: `configure(timelock, distributor, guard)` can only be called once by the owner.


### `ProposalManager` — `src/modules/ProposalManager.sol`

This will handle the proposal creation and state transitions. We will use EIP-217 signature from the proposer. It will bind the full proposal contents to the proposer's address, a per-signer nonce, a deadline, the chain ID (for cross chain), and the contract address.

**Proposal lifecycle:**

```
propose()  -- initially at Pending    (sig verified, nonce++, digestUsed set, guard checked)
commit()   --  Queued     (proposer only can commit; timelockExecutor.queue() called)
cancel()   -- Cancelled  (proposer only can cancel only Pending proposals)
[after execute] → Executed  (will be set by timelock via markExecuted())
```

We need a unique finger print (hash) that is unique to every proposal and from any proposer. Since every proposal have unique ID, type, target, to, value, data and nonce, we can hash this to get the hash. This will then be used as the `opHash`. And the `TimeLockExecutor` will keep track of this `opHash` to prevent replay attack.

So when it is time to propose, the `ProposalManager` will read the balance of the proposal from the governance token and pass it to the check proposal in the governance guard. This will ensure that flash-loan attacks cannot alter the balance, as we will allow this check and the loan repayment to happen in the same transaction.

### `TimelockExecutor` — `src/modules/TimelockExecutor.sol`

This part will handle the staging areas. It will stores queued operations and enforces the minimum delay before execution. queue takes the proposal id and the opHash - making it very unique and can't be alters, any changes generates a different opHash. `queue(proposalId, opHash)` can only be called by the `ProposalManager`. And it computes `readyAt = block.timestamp + minDelay` and derives a `queueId = keccak256(proposalId ++ opHash ++ block.timestamp)`. The timestamp component ensures that the same proposal can be re-queued after cancellation without a `queueId` collision.

**`execute(queueId)`** — enforces all of the following before dispatching:
1. The op is not already executed or cancelled.
2. `block.timestamp >= readyAt` (delay enforced).
3. `block.timestamp < readyAt + GRACE_PERIOD` (14-day window; stale ops cannot be executed).
4. `opHashExecuted[opHash]` is false (content-based replay prevention).

CEI ordering: both `op.executed` and `opHashExecuted[opHash]` are set to `true` before any external call. The `nonReentrant` lock provides a second layer.

After state updates, the executor fetches proposal details from `ProposalManager`, marks the proposal executed via `markExecuted`, then dispatches to `AresTreasury`.

**`cancel(queueId)`** — callable by admin or `proposalManager`.

### `RewardDistributor` — `src/modules/RewardDistributor.sol`

Distributes rewards to contributors via Merkle proofs. Each epoch is configured independently with its own Merkle root, token address, and total allocation.

**Bitmap deduplication:** claimed indices are tracked with a `mapping(uint256 epoch => mapping(uint256 wordIndex => uint256 bitmap))`. Each `uint256` word covers 256 indices. The bitmap bit is set before the transfer call (CEI), so a reentrant claim attempt on the same index is blocked even before the nonReentrant lock would catch it.

`claim(epoch, index, contributor, amount, proof)` verifies the Merkle proof using `MerkleLib.verify`, then calls `AresTreasury.executeTransfer` which applies the spending cap check through `GovernanceGuard`.

### `GovernanceGuard` — `src/modules/GovernanceGuard.sol`

Two independent guards:

1. **Proposer balance gate** — `checkProposal(proposer, balance)` requires `balance >= minProposerBalance`. Called by `ProposalManager` at propose time with the live `balanceOf` reading.

2. **Rolling window spending cap** — `checkSpendingLimit(token, amount)` computes `windowStart = (block.timestamp / spendingWindow) * spendingWindow` and checks `_windowSpent[token][windowStart] + amount <= tokenCap[token]`. A token cap of zero means uncapped. `recordSpend` is called by `AresTreasury` after the check passes.

Per-token caps are set by admin via `setTokenCap`. Windows reset automatically by arithmetic on `block.timestamp` — no explicit reset call is needed.

## Libraries

### `EIP712Lib` — `src/libraries/EIP712Lib.sol`

For this part, I used documentations and references. The goal here is to implement everything from scratch handling pure library with two functions:

- `domainSeparator(nameHash, versionHash, verifyingContract)` — produces the EIP-712 domain hash using `block.chainid` for cross-chain replay protection.
- `proposalDigest(...)` — encodes the `Proposal` struct and returns `keccak256("\x19\x01" || domainSep || structHash)`.

Type strings are committed as compile-time constants (`DOMAIN_TYPEHASH`, `PROPOSAL_TYPEHASH`).

### `MerkleLib` — `src/libraries/MerkleLib.sol`

Pure library. `leafHash(index, contributor, amount)` uses `abi.encodePacked` to match standard off-chain Merkle tree construction. `verify(proof, root, leaf)` iterates the proof with sorted-pair hashing: `computed <= proofElement ? hash(computed, proof[i]) : hash(proof[i], computed)`.

### `SignatureLib` — `src/libraries/SignatureLib.sol`

Pure library. `recover(digest, sig)` splits the 65-byte signature using inline assembly (avoids stack overhead), rejects high-s values (`s > SECP256K1_N/2`) to prevent signature malleability, normalises `v` from 0/1 to 27/28, and calls `ecrecover`. Returns `address(0)` on any failure path.


## Interfaces

- `IERC20.sol`: Full EIP-20 interface: name, symbol, decimals, totalSupply, balanceOf, transfer, allowance, approve, transferFrom
- `IAresTreasury.sol`: executeTransfer, executeCall
- `IProposalManager.sol`: ProposalType enum, ProposalState enum, Proposal struct, getProposal
- `IGovernanceGuard.sol`: checkProposal, checkSpendingLimit, recordSpend |


