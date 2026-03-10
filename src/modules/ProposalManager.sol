// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "../interfaces/IProposalManager.sol";
import "../interfaces/IERC20.sol";
import "../interfaces/IGovernanceGuard.sol";
import "../libraries/EIP712Lib.sol";
import "../libraries/SignatureLib.sol";

interface ITimelockExecutor {
    function queue(uint256 proposalId, bytes32 opHash) external returns (bytes32 queueId);
}

contract ProposalManager is IProposalManager {
    address public admin;
    address public timelockExecutor;
    address public governanceGuard;
    address public governanceToken;
    bytes32 public DOMAIN_SEPARATOR;
    uint256 public proposalCount;
    mapping(uint256 => Proposal) private _proposals;
    mapping(address => uint256) public nonces;
    mapping(bytes32 => bool) public digestUsed;
    uint256 private _lock;
    bool private _timelockSet;
    bool private _guardSet;



    event ProposalCreated(uint256 indexed proposalId, address indexed proposer, ProposalType proposalType);
    event ProposalQueued(uint256 indexed proposalId, bytes32 queueId);
    event ProposalCancelled(uint256 indexed proposalId);

    modifier onlyAdmin() {
        require(msg.sender == admin, "ProposalManager: not admin");
        _;
    }

    modifier nonReentrant() {
        require(_lock == 0, "ProposalManager: reentrant");
        _lock = 1;
        _;
        _lock = 0;
    }

    constructor(address _admin, address _governanceToken) {
        admin = _admin;
        governanceToken = _governanceToken;
        DOMAIN_SEPARATOR = EIP712Lib.domainSeparator(
            keccak256("AresProtocol"),
            keccak256("1"),
            address(this)
        );
    }

    function setTimelockExecutor(address _timelock) external onlyAdmin {
        require(!_timelockSet, "ProposalManager: timelock already set");
        _timelockSet = true;
        timelockExecutor = _timelock;
    }

    function setGovernanceGuard(address _guard) external onlyAdmin {
        require(!_guardSet, "ProposalManager: guard already set");
        _guardSet = true;
        governanceGuard = _guard;
    }

    function propose(
        ProposalType proposalType,
        address target,
        address to,
        uint256 value,
        bytes calldata data,
        uint256 deadline,
        bytes calldata sig
    ) external nonReentrant returns (uint256 proposalId) {
        require(block.timestamp <= deadline, "ProposalManager: expired");

        uint256 nonce = nonces[msg.sender];
        bytes32 dataHash = keccak256(data);

        bytes32 digest = EIP712Lib.proposalDigest(
            DOMAIN_SEPARATOR,
            proposalType,
            target,
            to,
            value,
            dataHash,
            nonce,
            deadline
        );

        require(!digestUsed[digest], "ProposalManager: digest already used");

        address signer = SignatureLib.recover(digest, sig);
        require(signer != address(0) && signer == msg.sender, "ProposalManager: invalid signature");
        digestUsed[digest] = true;
        nonces[msg.sender] = nonce + 1;
        uint256 balance = IERC20(governanceToken).balanceOf(msg.sender);
        if (governanceGuard != address(0)) {
            IGovernanceGuard(governanceGuard).checkProposal(msg.sender, balance);
        }

        // Build opHash
        bytes32 opHash = keccak256(abi.encodePacked(
            proposalCount,
            proposalType,
            target,
            to,
            value,
            dataHash,
            nonce
        ));

        proposalId = proposalCount++;

        _proposals[proposalId] = Proposal({
            id: proposalId,
            proposalType: proposalType,
            proposer: msg.sender,
            target: target,
            to: to,
            value: value,
            data: data,
            nonce: nonce,
            deadline: deadline,
            state: ProposalState.Pending,
            opHash: opHash
        });

        emit ProposalCreated(proposalId, msg.sender, proposalType);
    }

    function commit(uint256 proposalId) external returns (bytes32 queueId) {
        Proposal storage staging = _proposals[proposalId];
        require(staging.proposer == msg.sender, "ProposalManager: not proposer");
        require(staging.state == ProposalState.Pending, "ProposalManager: not pending");

        staging.state = ProposalState.Queued;

        queueId = ITimelockExecutor(timelockExecutor).queue(proposalId, staging.opHash);

        emit ProposalQueued(proposalId, queueId);
    }

    function cancel(uint256 proposalId) external {
        Proposal storage staging = _proposals[proposalId];
        require(staging.proposer == msg.sender, "ProposalManager: not proposer");
        require(staging.state == ProposalState.Pending, "ProposalManager: not pending");

        staging.state = ProposalState.Cancelled;

        emit ProposalCancelled(proposalId);
    }

    function markExecuted(uint256 proposalId) external {
        require(msg.sender == timelockExecutor, "ProposalManager: not timelock");
        _proposals[proposalId].state = ProposalState.Executed;
    }

    function getProposal(uint256 proposalId) external view returns (Proposal memory) {
        return _proposals[proposalId];
    }
}
