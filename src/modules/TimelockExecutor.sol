// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "../interfaces/IProposalManager.sol";
import "../interfaces/IAresTreasury.sol";

interface IProposalManagerExt is IProposalManager {
    function markExecuted(uint256 proposalId) external;
}

contract TimelockExecutor {
    struct QueuedOp {
        uint256 proposalId;
        bytes32 opHash;
        uint256 readyAt;
        bool executed;
        bool cancelled;
    }

    address public admin;
    address public proposalManager;
    address public treasury;
    uint256 public minDelay;
    uint256 public constant GRACE_PERIOD = 14 days;

    mapping(bytes32 => QueuedOp) private _ops;
    mapping(bytes32 => bool) public opHashExecuted;

    uint256 private _lock;

    bool private _treasurySet;
    bool private _proposalManagerSet;

    event Queued(bytes32 indexed queueId, uint256 indexed proposalId, bytes32 opHash, uint256 readyAt);
    event Executed(bytes32 indexed queueId, uint256 indexed proposalId);
    event Cancelled(bytes32 indexed queueId);

    modifier onlyAdmin() {
        require(msg.sender == admin, "TimelockExecutor: not admin");
        _;
    }

    modifier onlyProposalManager() {
        require(msg.sender == proposalManager, "TimelockExecutor: not proposalManager");
        _;
    }

    modifier nonReentrant() {
        require(_lock == 0, "TimelockExecutor: reentrant");
        _lock = 1;
        _;
        _lock = 0;
    }

    constructor(address _admin, uint256 _minDelay) {
        admin = _admin;
        minDelay = _minDelay;
    }

    function setTreasury(address _treasury) external onlyAdmin {
        require(!_treasurySet, "TimelockExecutor: treasury already set");
        _treasurySet = true;
        treasury = _treasury;
    }

    function setProposalManager(address _proposalManager) external onlyAdmin {
        require(!_proposalManagerSet, "TimelockExecutor: proposalManager already set");
        _proposalManagerSet = true;
        proposalManager = _proposalManager;
    }

    function queue(uint256 proposalId, bytes32 opHash) external onlyProposalManager returns (bytes32 queueId) {
        require(!opHashExecuted[opHash], "TimelockExecutor: already executed");

        uint256 readyAt = block.timestamp + minDelay;
        queueId = keccak256(abi.encodePacked(proposalId, opHash, block.timestamp));

        _ops[queueId] = QueuedOp({
            proposalId: proposalId,
            opHash: opHash,
            readyAt: readyAt,
            executed: false,
            cancelled: false
        });

        emit Queued(queueId, proposalId, opHash, readyAt);
    }

    function execute(bytes32 queueId) external nonReentrant {
        QueuedOp storage op = _ops[queueId];
        require(!op.executed, "TimelockExecutor: already executed");
        require(!op.cancelled, "TimelockExecutor: cancelled");
        require(op.readyAt != 0, "TimelockExecutor: unknown op");
        require(block.timestamp >= op.readyAt, "TimelockExecutor: too early");
        require(block.timestamp < op.readyAt + GRACE_PERIOD, "TimelockExecutor: expired");
        require(!opHashExecuted[op.opHash], "TimelockExecutor: opHash already executed");

        // CEI -- mark before dispatch
        op.executed = true;
        opHashExecuted[op.opHash] = true;

        // Fetch proposal details for dispatch
        Proposal memory p = IProposalManagerExt(proposalManager).getProposal(op.proposalId);

        // Mark proposal as executed in ProposalManager
        IProposalManagerExt(proposalManager).markExecuted(op.proposalId);

        // Dispatch to treasury
        if (p.proposalType == ProposalType.Transfer) {
            IAresTreasury(treasury).executeTransfer(p.target, p.to, p.value);
        } else {
            IAresTreasury(treasury).executeCall(p.target, p.data, p.value);
        }

        emit Executed(queueId, op.proposalId);
    }
    function cancel(bytes32 queueId) external {
        require(
            msg.sender == admin || msg.sender == proposalManager,
            "TimelockExecutor: not authorized"
        );
        QueuedOp storage op = _ops[queueId];
        require(!op.executed, "TimelockExecutor: already executed");
        require(!op.cancelled, "TimelockExecutor: already cancelled");
        op.cancelled = true;
        emit Cancelled(queueId);
    }

    function getOp(bytes32 queueId) external view returns (QueuedOp memory) {
        return _ops[queueId];
    }
}
