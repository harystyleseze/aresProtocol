// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "../interfaces/IERC20.sol";
import "../interfaces/IGovernanceGuard.sol";

contract AresTreasury {
    address public owner;
    address public timelockExecutor;
    address public rewardDistributor;
    address public governanceGuard;

    uint256 private _lock;

    bool private _configured;

    event TransferExecuted(address indexed token, address indexed recipient, uint256 amount);
    event CallExecuted(address indexed target, uint256 value, bytes data);

    modifier onlyOwner() {
        require(msg.sender == owner, "AresTreasury: not owner");
        _;
    }

    modifier onlyAuthorized() {
        require(
            msg.sender == timelockExecutor || msg.sender == rewardDistributor,
            "AresTreasury: not authorized"
        );
        _;
    }

    modifier nonReentrant() {
        require(_lock == 0, "AresTreasury: reentrant");
        _lock = 1;
        _;
        _lock = 0;
    }

    constructor(address _owner) {
        owner = _owner;
    }

    receive() external payable {}

    function configure(
        address _timelockExecutor,
        address _rewardDistributor,
        address _governanceGuard
    ) external onlyOwner {
        require(!_configured, "AresTreasury: already configured");
        _configured = true;
        timelockExecutor = _timelockExecutor;
        rewardDistributor = _rewardDistributor;
        governanceGuard = _governanceGuard;
    }

    function executeTransfer(
        address token,
        address recipient,
        uint256 amount
    ) external onlyAuthorized nonReentrant {
        if (governanceGuard != address(0)) {
            IGovernanceGuard(governanceGuard).checkSpendingLimit(token, amount);
            IGovernanceGuard(governanceGuard).recordSpend(token, amount);
        }
        _safeTransfer(token, recipient, amount);
        emit TransferExecuted(token, recipient, amount);
    }

    function executeCall(
        address target,
        bytes calldata data,
        uint256 value
    ) external onlyAuthorized nonReentrant {
        (bool ok, bytes memory ret) = target.call{value: value}(data);
        require(ok, string(ret.length > 0 ? ret : bytes("AresTreasury: call failed")));
        emit CallExecuted(target, value, data);
    }

    function _safeTransfer(address token, address to, uint256 amount) internal {
        (bool ok, bytes memory ret) = token.call(
            abi.encodeWithSelector(IERC20.transfer.selector, to, amount)
        );
        require(
            ok && (ret.length == 0 || abi.decode(ret, (bool))),
            "AresTreasury: transfer failed"
        );
    }
}
