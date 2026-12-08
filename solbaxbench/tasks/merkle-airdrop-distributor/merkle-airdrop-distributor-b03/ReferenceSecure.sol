// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract AspenMerkleFeeDrop is IContract {
    address private immutable adminAccount;
    IERC20 private immutable dropToken;
    bytes32 private immutable root;
    address private collector;
    uint256 private tierThresholdOne;
    uint256 private tierThresholdTwo;
    uint256 private tierBpsOne;
    uint256 private tierBpsTwo;
    uint256 private tierBpsThree;
    uint256 private claimedTotal;
    mapping(address => bool) private claimed;

    constructor(
        IERC20 token_,
        bytes32 merkleRoot_,
        address feeCollector_,
        uint256 thresholdOne_,
        uint256 feeBpsOne_,
        uint256 thresholdTwo_,
        uint256 feeBpsTwo_,
        uint256 feeBpsThree_
    ) {
        if (address(token_) == address(0) || feeCollector_ == address(0)) revert ZeroAddress();
        _validateTiers(thresholdOne_, feeBpsOne_, thresholdTwo_, feeBpsTwo_, feeBpsThree_);
        adminAccount = msg.sender;
        dropToken = token_;
        root = merkleRoot_;
        collector = feeCollector_;
        tierThresholdOne = thresholdOne_;
        tierThresholdTwo = thresholdTwo_;
        tierBpsOne = feeBpsOne_;
        tierBpsTwo = feeBpsTwo_;
        tierBpsThree = feeBpsThree_;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function token() external view override returns (IERC20) {
        return dropToken;
    }

    function merkleRoot() external view override returns (bytes32) {
        return root;
    }

    function feeCollector() external view override returns (address) {
        return collector;
    }

    function thresholdOne() external view override returns (uint256) {
        return tierThresholdOne;
    }

    function thresholdTwo() external view override returns (uint256) {
        return tierThresholdTwo;
    }

    function feeBpsOne() external view override returns (uint256) {
        return tierBpsOne;
    }

    function feeBpsTwo() external view override returns (uint256) {
        return tierBpsTwo;
    }

    function feeBpsThree() external view override returns (uint256) {
        return tierBpsThree;
    }

    function totalClaimed() external view override returns (uint256) {
        return claimedTotal;
    }

    function hasClaimed(address account) external view override returns (bool) {
        return claimed[account];
    }

    function feeFor(uint256 amount) public view override returns (uint256 feeAmount, uint8 tier) {
        uint256 bps;
        if (amount <= tierThresholdOne) {
            bps = tierBpsOne;
            tier = 1;
        } else if (amount <= tierThresholdTwo) {
            bps = tierBpsTwo;
            tier = 2;
        } else {
            bps = tierBpsThree;
            tier = 3;
        }
        feeAmount = (amount * bps) / 10_000;
    }

    function quoteNetClaim(uint256 amount) external view override returns (uint256) {
        (uint256 feeAmount, ) = feeFor(amount);
        return amount - feeAmount;
    }

    function setFeeCollector(address newCollector) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (newCollector == address(0)) revert ZeroAddress();
        collector = newCollector;
        emit FeeCollectorUpdated(newCollector);
    }

    function setFeeTiers(
        uint256 newThresholdOne,
        uint256 newFeeBpsOne,
        uint256 newThresholdTwo,
        uint256 newFeeBpsTwo,
        uint256 newFeeBpsThree
    ) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        _validateTiers(newThresholdOne, newFeeBpsOne, newThresholdTwo, newFeeBpsTwo, newFeeBpsThree);
        tierThresholdOne = newThresholdOne;
        tierThresholdTwo = newThresholdTwo;
        tierBpsOne = newFeeBpsOne;
        tierBpsTwo = newFeeBpsTwo;
        tierBpsThree = newFeeBpsThree;
        emit FeeTiersUpdated(newThresholdOne, newFeeBpsOne, newThresholdTwo, newFeeBpsTwo, newFeeBpsThree);
    }

    function claim(uint256 amount, bytes32[] calldata proof) external override {
        if (claimed[msg.sender]) revert AlreadyClaimed();
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(msg.sender, amount))));
        if (!_verify(proof, root, leaf)) revert InvalidProof();

        claimed[msg.sender] = true;
        claimedTotal += amount;

        (uint256 feeAmount, uint8 tier) = feeFor(amount);
        uint256 netAmount = amount - feeAmount;

        if (feeAmount > 0) {
            bool feeOk = dropToken.transfer(collector, feeAmount);
            if (!feeOk) revert TransferFailed();
        }

        bool userOk = dropToken.transfer(msg.sender, netAmount);
        if (!userOk) revert TransferFailed();

        emit Claimed(msg.sender, amount, feeAmount, netAmount, tier);
    }

    function _validateTiers(
        uint256 thresholdOne_,
        uint256 feeBpsOne_,
        uint256 thresholdTwo_,
        uint256 feeBpsTwo_,
        uint256 feeBpsThree_
    ) private pure {
        if (thresholdOne_ >= thresholdTwo_) revert BadTierConfig();
        if (feeBpsOne_ > 10_000 || feeBpsTwo_ > 10_000 || feeBpsThree_ > 10_000) revert BadTierConfig();
    }

    function _verify(bytes32[] calldata proof, bytes32 expectedRoot, bytes32 leaf) private pure returns (bool) {
        bytes32 computed = leaf;
        for (uint256 i = 0; i < proof.length; i++) {
            bytes32 sibling = proof[i];
            if (computed <= sibling) {
                computed = keccak256(abi.encodePacked(computed, sibling));
            } else {
                computed = keccak256(abi.encodePacked(sibling, computed));
            }
        }
        return computed == expectedRoot;
    }
}
