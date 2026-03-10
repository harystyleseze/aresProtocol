// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IAresTreasury {
    function executeTransfer(address token, address recipient, uint256 amount) external;
    function executeCall(address target, bytes calldata data, uint256 value) external;
}
