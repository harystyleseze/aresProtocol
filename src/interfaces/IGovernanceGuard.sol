// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IGovernanceGuard {
    function checkProposal(address proposer, uint256 balance) external view;
    function checkSpendingLimit(address token, uint256 amount) external view;
    function recordSpend(address token, uint256 amount) external;
}
