// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/core/AresToken.sol";
import "../src/core/AresTreasury.sol";
import "../src/modules/GovernanceGuard.sol";
import "../src/modules/ProposalManager.sol";
import "../src/modules/TimelockExecutor.sol";
import "../src/modules/RewardDistributor.sol";
import "../src/interfaces/IProposalManager.sol";
import "../src/libraries/MerkleLib.sol";

contract ARESERC20 {
    string public name = "AresToken";
    string public symbol = "ARES";
    uint8 public decimals = 18;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    function mint(address to, uint256 amount) external {
        totalSupply = totalSupply + amount;
        balanceOf[to] = balanceOf[to] + amount;
        emit Transfer(address(0), to, amount);
    }

    function transfer(address to, uint256 value) external returns (bool) {
        require(balanceOf[msg.sender] >= value, "insufficient");
        balanceOf[msg.sender] = balanceOf[msg.sender] - value;
        balanceOf[to] = balanceOf[to] + value;
        emit Transfer(msg.sender, to, value);
        return true;
    }

    function approve(address spender, uint256 value) external returns (bool) {
        allowance[msg.sender][spender] = value;
        emit Approval(msg.sender, spender, value);
        return true;
    }

    function transferFrom(address from, address to, uint256 value) external returns (bool) {
        require(allowance[from][msg.sender] >= value, "allowance");
        require(balanceOf[from] >= value, "insufficient");
        allowance[from][msg.sender] = allowance[from][msg.sender] - value;
        balanceOf[from] = balanceOf[from] - value;
        balanceOf[to] = balanceOf[to] + value;
        emit Transfer(from, to, value);
        return true;
    }
}

contract MaliciousReceiver {
    TimelockExecutor public timelock;
    bytes32 public targetQueueId;
    bool public attacked;

    constructor(address _timelock) {
        timelock = TimelockExecutor(_timelock);
    }

    function setTarget(bytes32 _queueId) external {
        targetQueueId = _queueId;
    }

    receive() external payable {
        if (!attacked) {
            attacked = true;
            timelock.execute(targetQueueId);
        }
    }
}

// test contract
contract AresProtocolTest is Test {
    AresToken        public govToken;
    ARESERC20        public rewardToken;
    AresTreasury     public treasury;
    GovernanceGuard  public guard;
    ProposalManager  public proposalMgr;
    TimelockExecutor public timelock;
    RewardDistributor public distributor;

    uint256 internal constant MIN_DELAY        = 2 days;
    uint256 internal constant SPENDING_WINDOW  = 7 days;
    uint256 internal constant MIN_BALANCE      = 1_000e18;
    uint256 internal constant TOKEN_CAP        = 10_000e18;

    uint256 internal proposerKey = 0xA11CE;
    address internal proposer;

    address internal admin;
    address internal alice = address(0xA11CE1);

    function setUp() public {
        admin    = address(this);
        proposer = vm.addr(proposerKey);
        govToken    = new AresToken("Ares", "ARES", admin);
        rewardToken = new ARESERC20();
        guard       = new GovernanceGuard(admin, SPENDING_WINDOW, MIN_BALANCE);
        timelock    = new TimelockExecutor(admin, MIN_DELAY);
        proposalMgr = new ProposalManager(admin, address(govToken));
        distributor = new RewardDistributor(admin);
        treasury    = new AresTreasury(admin);

        guard.setTreasury(address(treasury));
        timelock.setTreasury(address(treasury));
        timelock.setProposalManager(address(proposalMgr));
        proposalMgr.setTimelockExecutor(address(timelock));
        proposalMgr.setGovernanceGuard(address(guard));
        distributor.setTreasury(address(treasury));
        treasury.configure(address(timelock), address(distributor), address(guard));
        govToken.mint(proposer, MIN_BALANCE);
        guard.setTokenCap(address(rewardToken), TOKEN_CAP);
    }

    function _sign(uint256 key, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    function _proposalDigest(
        ProposalType pType,
        address target,
        address to,
        uint256 value,
        bytes memory data,
        uint256 nonce,
        uint256 deadline
    ) internal view returns (bytes32) {
        bytes32 domSep = proposalMgr.DOMAIN_SEPARATOR();
        bytes32 PROPOSAL_TYPEHASH = keccak256(
            "Proposal(uint8 proposalType,address target,address to,uint256 value,bytes32 dataHash,uint256 nonce,uint256 deadline)"
        );
        bytes32 structHash = keccak256(abi.encode(
            PROPOSAL_TYPEHASH,
            uint8(pType),
            target,
            to,
            value,
            keccak256(data),
            nonce,
            deadline
        ));
        return keccak256(abi.encodePacked("\x19\x01", domSep, structHash));
    }

    function _propose(
        ProposalType pType,
        address target,
        address to,
        uint256 value,
        bytes memory data,
        uint256 deadline
    ) internal returns (uint256 proposalId) {
        uint256 nonce = proposalMgr.nonces(proposer);
        bytes32 digest = _proposalDigest(pType, target, to, value, data, nonce, deadline);
        bytes memory sig = _sign(proposerKey, digest);

        vm.prank(proposer);
        proposalId = proposalMgr.propose(pType, target, to, value, data, deadline, sig);
    }

    function _commit(uint256 proposalId) internal returns (bytes32 queueId) {
        vm.recordLogs();
        vm.prank(proposer);
        proposalMgr.commit(proposalId);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == address(timelock)) {
                queueId = logs[i].topics[1];
                break;
            }
        }
    }

    // positive tests section
    function test_TransferLifecycle() public {

        rewardToken.mint(address(treasury), 5_000e18);

        uint256 t0 = block.timestamp;
        uint256 afterDelay = t0 + MIN_DELAY + 1;
        uint256 deadline = t0 + 1 days;

        uint256 proposalId = _propose(
            ProposalType.Transfer,
            address(rewardToken),
            alice,
            1_000e18,
            "",
            deadline
        );

        bytes32 queueId = _commit(proposalId);

        vm.warp(afterDelay);
        timelock.execute(queueId);

        assertEq(rewardToken.balanceOf(alice), 1_000e18, "alice should receive tokens");
        assertEq(
            uint8(proposalMgr.getProposal(proposalId).state),
            uint8(ProposalState.Executed),
            "proposal should be Executed"
        );
    }

    function test_CallLifecycle() public {
        // Fund treasury with ETH
        vm.deal(address(treasury), 1 ether);

        uint256 t0 = block.timestamp;
        uint256 afterDelay = t0 + MIN_DELAY + 1;
        uint256 deadline = t0 + 1 days;

        uint256 proposalId = _propose(
            ProposalType.Call,
            alice,
            address(0),
            0.5 ether,
            "",
            deadline
        );

        bytes32 queueId = _commit(proposalId);

        uint256 aliceBalBefore = alice.balance;
        vm.warp(afterDelay);
        timelock.execute(queueId);

        assertEq(alice.balance - aliceBalBefore, 0.5 ether, "alice should receive ETH");
    }

    function test_SignatureVerification() public {
        uint256 nonceBefore = proposalMgr.nonces(proposer);
        uint256 deadline = block.timestamp + 1 days;

        _propose(ProposalType.Transfer, address(rewardToken), alice, 100e18, "", deadline);

        assertEq(proposalMgr.nonces(proposer), nonceBefore + 1, "nonce should increment");
    }

    function test_MerkleClaim() public {
        address contributor = address(0xC0FFEE);
        uint256 amount = 500e18;
        uint256 index = 0;

        // Build a single-leaf Merkle tree
        bytes32 leaf = MerkleLib.leafHash(index, contributor, amount);
        bytes32 root = leaf;

        // Set up epoch
        rewardToken.mint(address(treasury), amount);
        distributor.setEpoch(1, root, address(rewardToken), amount);
        guard.setTokenCap(address(rewardToken), type(uint256).max);

        bytes32[] memory proof = new bytes32[](0);
        distributor.claim(1, index, contributor, amount, proof);

        assertEq(rewardToken.balanceOf(contributor), amount, "contributor should receive tokens");
        assertTrue(distributor.isClaimed(1, index), "should be marked claimed");
    }

    // Admin can update epoch root; new claims are valid
    function test_EpochRootUpdate() public {
        address contributor2 = address(0xBEEF);
        uint256 amount = 300e18;
        uint256 index = 0;

        bytes32 leaf = MerkleLib.leafHash(index, contributor2, amount);
        bytes32 newRoot = leaf;

        rewardToken.mint(address(treasury), amount);
        distributor.setEpoch(2, newRoot, address(rewardToken), amount);
        guard.setTokenCap(address(rewardToken), type(uint256).max);

        bytes32[] memory proof = new bytes32[](0);
        distributor.claim(2, index, contributor2, amount, proof);

        assertEq(rewardToken.balanceOf(contributor2), amount);
    }

    function test_SpendingWindowReset() public {
        rewardToken.mint(address(treasury), TOKEN_CAP * 2);
        guard.setTokenCap(address(rewardToken), TOKEN_CAP);

        uint256 t0 = block.timestamp;
        uint256 afterDelay1  = t0 + MIN_DELAY + 1;
        uint256 inWindow2    = t0 + SPENDING_WINDOW + 1;
        uint256 afterDelay2  = inWindow2 + MIN_DELAY + 1;

        uint256 p1 = _propose(
            ProposalType.Transfer,
            address(rewardToken),
            alice,
            TOKEN_CAP / 2,
            "",
            t0 + 1 days
        );
        bytes32 q1 = _commit(p1);
        vm.warp(afterDelay1);
        timelock.execute(q1);
        assertEq(rewardToken.balanceOf(alice), TOKEN_CAP / 2);

        vm.warp(inWindow2);



        uint256 p2 = _propose(
            ProposalType.Transfer,
            address(rewardToken),
            alice,
            TOKEN_CAP / 2,
            "",
            inWindow2 + 1 days
        );
        bytes32 q2 = _commit(p2);
        vm.warp(afterDelay2);
        timelock.execute(q2);
        assertEq(rewardToken.balanceOf(alice), TOKEN_CAP);
    }



    // Negative tests section
    function test_Revert_Reentrancy() public {
        vm.deal(address(treasury), 1 ether);

        MaliciousReceiver attacker = new MaliciousReceiver(address(timelock));

        uint256 t0 = block.timestamp;
        uint256 afterDelay = t0 + MIN_DELAY + 1;
        uint256 deadline = t0 + 1 days;

        uint256 proposalId = _propose(
            ProposalType.Call,
            address(attacker),
            address(0),
            0.1 ether,
            "",
            deadline
        );
        bytes32 queueId = _commit(proposalId);
        attacker.setTarget(queueId);

        vm.warp(afterDelay);
        vm.expectRevert();
        timelock.execute(queueId);
    }

    function test_Revert_DoubleClaim() public {
        address contributor = address(0xC0FFEE);
        uint256 amount = 500e18;
        uint256 index = 0;

        bytes32 leaf = MerkleLib.leafHash(index, contributor, amount);
        bytes32 root = leaf;

        rewardToken.mint(address(treasury), amount * 2);
        distributor.setEpoch(3, root, address(rewardToken), amount);
        guard.setTokenCap(address(rewardToken), type(uint256).max);

        bytes32[] memory proof = new bytes32[](0);
        distributor.claim(3, index, contributor, amount, proof);

        vm.expectRevert("RewardDistributor: already claimed");
        distributor.claim(3, index, contributor, amount, proof);
    }

    function test_Revert_InvalidSignature() public {
        uint256 wrongKey = 0xBAD;
        uint256 nonce = proposalMgr.nonces(proposer);
        uint256 deadline = block.timestamp + 1 days;

        bytes32 digest = _proposalDigest(
            ProposalType.Transfer, address(rewardToken), alice, 100e18, "", nonce, deadline
        );
        bytes memory sig = _sign(wrongKey, digest);

        vm.prank(proposer);
        vm.expectRevert("ProposalManager: invalid signature");
        proposalMgr.propose(
            ProposalType.Transfer, address(rewardToken), alice, 100e18, "", deadline, sig
        );
    }

    

    function test_Revert_PrematureExecution() public {
        rewardToken.mint(address(treasury), 1_000e18);
        uint256 deadline = block.timestamp + 1 days;

        uint256 proposalId = _propose(
            ProposalType.Transfer, address(rewardToken), alice, 100e18, "", deadline
        );
        bytes32 queueId = _commit(proposalId);

        // execute immediately
        vm.expectRevert("TimelockExecutor: too early");
        timelock.execute(queueId);
    }

    // Re-executing same queueId reverts
    function test_Revert_ProposalReplay() public {
        rewardToken.mint(address(treasury), 5_000e18);

        uint256 t0 = block.timestamp;
        uint256 afterDelay = t0 + MIN_DELAY + 1;
        uint256 deadline = t0 + 1 days;

        uint256 proposalId = _propose(
            ProposalType.Transfer, address(rewardToken), alice, 100e18, "", deadline
        );
        bytes32 queueId = _commit(proposalId);

        vm.warp(afterDelay);
        timelock.execute(queueId);

        vm.expectRevert("TimelockExecutor: already executed");
        timelock.execute(queueId);
    }

    function test_Revert_SignatureReplay() public {
        uint256 deadline = block.timestamp + 1 days;
        uint256 nonce = proposalMgr.nonces(proposer);

        bytes32 digest = _proposalDigest(
            ProposalType.Transfer, address(rewardToken), alice, 100e18, "", nonce, deadline
        );
        bytes memory sig = _sign(proposerKey, digest);

        vm.prank(proposer);
        proposalMgr.propose(
            ProposalType.Transfer, address(rewardToken), alice, 100e18, "", deadline, sig
        );

        bytes32 nonceSlot = keccak256(abi.encode(proposer, uint256(7)));
        vm.store(address(proposalMgr), nonceSlot, bytes32(uint256(0)));
        vm.prank(proposer);
        vm.expectRevert("ProposalManager: digest already used");
        proposalMgr.propose(
            ProposalType.Transfer, address(rewardToken), alice, 100e18, "", deadline, sig
        );
    }

    function test_Revert_UnauthorizedTransfer() public {
        rewardToken.mint(address(treasury), 1_000e18);

        vm.prank(alice);
        vm.expectRevert("AresTreasury: not authorized");
        treasury.executeTransfer(address(rewardToken), alice, 100e18);
    }

    function test_Revert_SpendingCapExceeded() public {
        guard.setTokenCap(address(rewardToken), 100e18);
        rewardToken.mint(address(treasury), 1_000e18);

        uint256 t0 = block.timestamp;
        uint256 afterDelay = t0 + MIN_DELAY + 1;
        uint256 deadline = t0 + 1 days;

        uint256 proposalId = _propose(
            ProposalType.Transfer, address(rewardToken), alice, 500e18, "", deadline
        );
        bytes32 queueId = _commit(proposalId);

        vm.warp(afterDelay);
        vm.expectRevert("GovernanceGuard: spending cap exceeded");
        timelock.execute(queueId);
    }

    // Invalid Merkle proof causes claim to revert
    function test_Revert_InvalidMerkleProof() public {
        address contributor = address(0xC0FFEE);
        uint256 amount = 500e18;
        uint256 index = 0;

        bytes32 leaf = MerkleLib.leafHash(index, contributor, amount);
        bytes32 root = leaf;

        rewardToken.mint(address(treasury), amount);
        distributor.setEpoch(4, root, address(rewardToken), amount);
        guard.setTokenCap(address(rewardToken), type(uint256).max);

        bytes32[] memory proof = new bytes32[](0);
        vm.expectRevert("RewardDistributor: invalid proof");
        distributor.claim(4, index, contributor, amount + 1, proof);
    }
}
