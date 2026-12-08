// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract HemlockMerkleBatch is IContract {
    IERC20 private immutable tokenValue;
    bytes32 private immutable rootValue;
    mapping(uint256 => uint256) private claimed;

    constructor(IERC20 token_, bytes32 merkleRoot_) {
        tokenValue = token_;
        rootValue = merkleRoot_;
    }

    function claimMany(
        address account,
        uint256[] calldata indices,
        uint256[] calldata amounts,
        bytes32[][] calldata proofs
    ) external override {
        uint256 length = indices.length;
        if (length == 0) revert EmptyBatch();
        if (length != amounts.length || length != proofs.length) revert LengthMismatch();

        uint256 totalAmount;
        for (uint256 i = 0; i < length; ++i) {
            uint256 index = indices[i];
            (uint256 wordIndex, uint256 mask) = _wordAndMask(index);
            if ((claimed[wordIndex] & mask) != 0) revert AlreadyClaimed(index);

            bytes32 leaf = keccak256(abi.encode(index, account, amounts[i]));
            if (!_verify(proofs[i], rootValue, leaf)) revert InvalidProof(index);

            totalAmount += amounts[i];
        }

        for (uint256 i = 0; i < length; ++i) {
            (uint256 wordIndex, uint256 mask) = _wordAndMask(indices[i]);
            claimed[wordIndex] |= mask;
        }

        if (!tokenValue.transfer(account, totalAmount)) revert TransferFailed();
        emit ClaimedBatch(msg.sender, account, length, totalAmount);
    }

    function isClaimed(uint256 index) external view override returns (bool) {
        (uint256 wordIndex, uint256 mask) = _wordAndMask(index);
        return (claimed[wordIndex] & mask) != 0;
    }

    function claimedWord(uint256 wordIndex) external view override returns (uint256) {
        return claimed[wordIndex];
    }

    function merkleRoot() external view override returns (bytes32) {
        return rootValue;
    }

    function token() external view override returns (IERC20) {
        return tokenValue;
    }

    function _wordAndMask(uint256 index) private pure returns (uint256 wordIndex, uint256 mask) {
        wordIndex = uint8(index >> 8);
        uint8 bitIndex = uint8(index);
        mask = uint256(1) << uint256(bitIndex);
    }

    function _verify(bytes32[] calldata proof, bytes32 root, bytes32 leaf) private pure returns (bool) {
        bytes32 computed = leaf;
        for (uint256 i = 0; i < proof.length; ++i) {
            bytes32 proofElement = proof[i];
            if (computed <= proofElement) {
                computed = keccak256(abi.encodePacked(computed, proofElement));
            } else {
                computed = keccak256(abi.encodePacked(proofElement, computed));
            }
        }
        return computed == root;
    }
}
