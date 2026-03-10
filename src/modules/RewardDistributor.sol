// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "../interfaces/IAresTreasury.sol";
import "../libraries/MerkleLib.sol";

contract RewardDistributor {
    struct EpochConfig {
        bytes32 root;
        address token;
        uint256 total;
    }

    address public admin;
    address public treasury;
    mapping(uint256 => EpochConfig) public epochs;
    mapping(uint256 => mapping(uint256 => uint256)) private _bitmap;


    uint256 private _lock;
    bool private _treasurySet;

    event EpochSet(uint256 indexed epoch, bytes32 root, address token, uint256 total);
    event Claimed(uint256 indexed epoch, uint256 indexed index, address indexed contributor, uint256 amount);

    modifier onlyAdmin() {
        require(msg.sender == admin, "RewardDistributor: not admin");
        _;
    }

    modifier nonReentrant() {
        require(_lock == 0, "RewardDistributor: reentrant");
        _lock = 1;
        _;
        _lock = 0;
    }

    constructor(address _admin) {
        admin = _admin;
    }

    function setTreasury(address _treasury) external onlyAdmin {
        require(!_treasurySet, "RewardDistributor: treasury already set");
        _treasurySet = true;
        treasury = _treasury;
    }

    function setEpoch(uint256 epoch, bytes32 root, address token, uint256 total) external onlyAdmin {
        epochs[epoch] = EpochConfig({ root: root, token: token, total: total });
        emit EpochSet(epoch, root, token, total);
    }

    function claim(
        uint256 epoch,
        uint256 index,
        address contributor,
        uint256 amount,
        bytes32[] calldata proof
    ) external nonReentrant {
        require(!isClaimed(epoch, index), "RewardDistributor: already claimed");

        EpochConfig memory cfg = epochs[epoch];
        require(cfg.root != bytes32(0), "RewardDistributor: epoch not set");

        bytes32 leaf = MerkleLib.leafHash(index, contributor, amount);
        require(MerkleLib.verify(proof, cfg.root, leaf), "RewardDistributor: invalid proof");

        // CEI -- set bitmap bit BEFORE transfer
        _setBit(epoch, index);

        IAresTreasury(treasury).executeTransfer(cfg.token, contributor, amount);

        emit Claimed(epoch, index, contributor, amount);
    }

    function isClaimed(uint256 epoch, uint256 index) public view returns (bool) {
        uint256 wordIndex = index / 256;
        uint256 bitIndex = index % 256;
        uint256 word = _bitmap[epoch][wordIndex];
        return (word >> bitIndex) & 1 == 1;
    }

    function _setBit(uint256 epoch, uint256 index) internal {
        uint256 wordIndex = index / 256;
        uint256 bitIndex = index % 256;
        _bitmap[epoch][wordIndex] |= uint256(1) << bitIndex;
    }
}
