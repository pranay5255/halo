// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract ZephyrCometMint is IContract {
    uint256 private constant TIER_SPAN = 100;

    mapping(address => bytes32) private commitments;
    mapping(address => uint256) private commitBlocks;
    mapping(uint256 => address) private owners;
    mapping(uint256 => uint8) private tiers;
    uint256 private minted;

    function commit(bytes32 commitment) external override {
        commitments[msg.sender] = commitment;
        commitBlocks[msg.sender] = block.number;
        emit Committed(msg.sender, commitment);
    }

    function reveal(bytes32 salt) external payable override {
        bytes32 stored = commitments[msg.sender];
        if (stored == bytes32(0)) revert NoCommitment();
        if (keccak256(abi.encode(salt, msg.sender)) != stored) revert CommitmentMismatch();
        uint256 roll = uint256(keccak256(abi.encode(salt, blockhash(commitBlocks[msg.sender]))));
        uint8 tier = _tierOfRoll(roll);
        uint256 fee = feeForTier(tier);
        if (msg.value < fee) revert InsufficientFee(fee, msg.value);
        commitments[msg.sender] = bytes32(0);
        commitBlocks[msg.sender] = 0;
        minted += 1;
        owners[minted] = msg.sender;
        tiers[minted] = tier;
        uint256 refund = msg.value - fee;
        if (refund > 0) {
            (bool ok, ) = msg.sender.call{value: refund}("");
            if (!ok) revert TransferFailed();
        }
        emit Minted(msg.sender, minted, tier, fee);
    }

    function feeForTier(uint8 tier) public view override returns (uint256) {
        if (tier == 0) return 0.01 ether;
        if (tier == 1) return 0.02 ether;
        if (tier == 2) return 0.05 ether;
        if (tier == 3) return 0.10 ether;
        revert InvalidTier(tier);
    }

    function tierOf(uint256 tokenId) external view override returns (uint8) {
        return tiers[tokenId];
    }

    function ownerOf(uint256 tokenId) external view override returns (address) {
        return owners[tokenId];
    }

    function totalMinted() external view override returns (uint256) {
        return minted;
    }

    function commitmentOf(address minter) external view override returns (bytes32) {
        return commitments[minter];
    }

    function _tierOfRoll(uint256 roll) private pure returns (uint8) {
        uint256 bucket = roll % TIER_SPAN;
        if (bucket < 50) return 0;
        if (bucket < 80) return 1;
        if (bucket < 95) return 2;
        return 3;
    }
}
