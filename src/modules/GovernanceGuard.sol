// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

contract GovernanceGuard {


    address public admin;
    address public treasury;
    uint256 public spendingWindow;
    uint256 public minProposerBalance;

    mapping(address => uint256) public tokenCap;
    mapping(address => mapping(uint256 => uint256)) private _windowSpent;
    bool private _treasurySet;

    event TokenCapSet(address indexed token, uint256 cap);
    event SpendRecorded(address indexed token, uint256 windowStart, uint256 amount);

    modifier onlyAdmin() {
        require(msg.sender == admin, "GovernanceGuard: not admin");
        _;
    }

    modifier onlyTreasury() {
        require(msg.sender == treasury, "GovernanceGuard: not treasury");
        _;
    }

    constructor(address _admin, uint256 _spendingWindow, uint256 _minProposerBalance) {
        admin = _admin;
        spendingWindow = _spendingWindow;
        minProposerBalance = _minProposerBalance;
    }

    function setTreasury(address _treasury) external onlyAdmin {
        require(!_treasurySet, "GovernanceGuard: treasury already set");
        _treasurySet = true;
        treasury = _treasury;
    }

    function setTokenCap(address token, uint256 cap) external onlyAdmin {
        tokenCap[token] = cap;
        emit TokenCapSet(token, cap);
    }

    function checkProposal(address, uint256 balance) external view {
        require(balance >= minProposerBalance, "GovernanceGuard: insufficient balance");
    }

    function checkSpendingLimit(address token, uint256 amount) external view {
        uint256 cap = tokenCap[token];
        if (cap == 0) return; 
        uint256 windowStart = (block.timestamp / spendingWindow) * spendingWindow;
        uint256 alreadySpent = _windowSpent[token][windowStart];
        require(alreadySpent + amount <= cap, "GovernanceGuard: spending cap exceeded");
    }

    function recordSpend(address token, uint256 amount) external onlyTreasury {
        uint256 windowStart = (block.timestamp / spendingWindow) * spendingWindow;
        _windowSpent[token][windowStart] = _windowSpent[token][windowStart] + amount;
        emit SpendRecorded(token, windowStart, amount);
    }

    function windowSpent(address token, uint256 windowStart) external view returns (uint256) {
        return _windowSpent[token][windowStart];
    }
}
