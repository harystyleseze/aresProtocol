# ARES PROTOCOL

Ares protocol is an asset management protocol that manages their erc20 token and also allow eth transfer.

## End-to-End Flow

### Treasury ERC-20 Transfer
```
1. Off-chain: proposer signs EIP-712 digest for a Transfer proposal.
2. proposer calls ProposalManager.propose(Transfer, token, recipient, amount, "", deadline, sig)
   → ProposalManager verifies sig, increments nonce, checks balance, stores Pending proposal.
3. proposer calls ProposalManager.commit(proposalId)
   → ProposalManager changes state to Queued, calls TimelockExecutor.queue(proposalId, opHash).
4. [wait minDelay]
5. Anyone calls TimelockExecutor.execute(queueId)
   → TimelockExecutor sets op.executed + opHashExecuted (CEI).
   → Calls ProposalManager.markExecuted.
   → Calls AresTreasury.executeTransfer(token, recipient, amount).
   → AresTreasury checks + records spend via GovernanceGuard.
   → AresTreasury calls token.transfer(recipient, amount).
```

### Reward Claim
```
1. Admin calls RewardDistributor.setEpoch(epoch, root, token, total).
2. Contributor calls RewardDistributor.claim(epoch, index, contributor, amount, proof).
   → Check bitmap (not claimed).
   → Verify Merkle proof.
   → Set bitmap bit (CEI).
   → Call AresTreasury.executeTransfer(token, contributor, amount).
   → AresTreasury checks + records spend via GovernanceGuard.
   → Token transferred to contributor.
```


## Build

```bash
forge build
```

## Test

```bash
forge test -vv
```
