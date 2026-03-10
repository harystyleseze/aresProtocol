// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

library SignatureLib {
    uint256 internal constant SECP256K1_N =
        0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    function recover(bytes32 digest, bytes calldata sig) internal pure returns (address) {
        if (sig.length != 65) return address(0);

        bytes32 r;
        bytes32 s;
        uint8 v;

        assembly {
            r := calldataload(sig.offset)
            s := calldataload(add(sig.offset, 32))
            v := byte(0, calldataload(add(sig.offset, 64)))
        }

        

        if (uint256(s) > SECP256K1_N / 2) return address(0);

        // Normalize v
        if (v < 27) v += 27;
        if (v != 27 && v != 28) return address(0);

        address signer = ecrecover(digest, v, r, s);
        return signer;
    }
}
