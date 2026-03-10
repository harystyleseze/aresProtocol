// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

enum ProposalType { Transfer, Call }

enum ProposalState { Pending, Queued, Executed, Cancelled }

struct Proposal {
    uint256 id;
    ProposalType proposalType;
    address proposer;
    address target; 
    address to;    
    uint256 value; 
    bytes   data;   
    uint256 nonce;
    uint256 deadline;
    ProposalState state;
    bytes32 opHash;
}

interface IProposalManager {
    function getProposal(uint256 proposalId) external view returns (Proposal memory);
}
