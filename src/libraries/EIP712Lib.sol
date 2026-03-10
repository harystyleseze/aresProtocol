// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "../interfaces/IProposalManager.sol";

library EIP712Lib {
    bytes32 internal constant DOMAIN_TYPEHASH = keccak256(
        "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
    );

    bytes32 internal constant PROPOSAL_TYPEHASH = keccak256(
        "Proposal(uint8 proposalType,address target,address to,uint256 value,bytes32 dataHash,uint256 nonce,uint256 deadline)"
    );

    function domainSeparator(
        bytes32 nameHash,
        bytes32 versionHash,
        address verifyingContract
    ) internal view returns (bytes32) {
        return keccak256(abi.encode(
            DOMAIN_TYPEHASH,
            nameHash,
            versionHash,
            block.chainid,
            verifyingContract
        ));
    }

    function proposalDigest(
        bytes32 domainSep,
        ProposalType proposalType,
        address target,
        address to,
        uint256 value,
        bytes32 dataHash,
        uint256 nonce,
        uint256 deadline
    ) internal pure returns (bytes32) {
        bytes32 structHash = keccak256(abi.encode(
            PROPOSAL_TYPEHASH,
            uint8(proposalType),
            target,
            to,
            value,
            dataHash,
            nonce,
            deadline
        ));
        return keccak256(abi.encodePacked("\x19\x01", domainSep, structHash));
    }
}
