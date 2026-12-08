// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract CypressTierVoucher is IContract {
    address private immutable adminAccount;
    IERC20 private immutable payoutToken;
    address private signerAccount;
    address private collectorAccount;
    uint256 private firstCap;
    uint256 private secondCap;
    uint16 private firstBps;
    uint16 private secondBps;
    uint16 private thirdBps;
    mapping(address => mapping(uint256 => uint256)) private claimedAmounts;

    constructor(
        address token_,
        address signer_,
        address feeCollector_,
        uint256 tierOneCap_,
        uint256 tierTwoCap_,
        uint16 tierOneBps_,
        uint16 tierTwoBps_,
        uint16 tierThreeBps_
    ) {
        if (token_ == address(0) || signer_ == address(0) || feeCollector_ == address(0)) revert ZeroAddress();
        _validateTierConfig(tierOneCap_, tierTwoCap_, tierOneBps_, tierTwoBps_, tierThreeBps_);
        adminAccount = msg.sender;
        payoutToken = IERC20(token_);
        signerAccount = signer_;
        collectorAccount = feeCollector_;
        firstCap = tierOneCap_;
        secondCap = tierTwoCap_;
        firstBps = tierOneBps_;
        secondBps = tierTwoBps_;
        thirdBps = tierThreeBps_;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function signer() external view override returns (address) {
        return signerAccount;
    }

    function feeCollector() external view override returns (address) {
        return collectorAccount;
    }

    function token() external view override returns (address) {
        return address(payoutToken);
    }

    function tierOneCap() external view override returns (uint256) {
        return firstCap;
    }

    function tierTwoCap() external view override returns (uint256) {
        return secondCap;
    }

    function tierOneBps() external view override returns (uint16) {
        return firstBps;
    }

    function tierTwoBps() external view override returns (uint16) {
        return secondBps;
    }

    function tierThreeBps() external view override returns (uint16) {
        return thirdBps;
    }

    function claimed(address account, uint256 nonce) external view override returns (uint256) {
        return claimedAmounts[account][nonce];
    }

    function voucherDigest(address account, uint256 totalAllocation, uint256 nonce, uint256 expiry) public view override returns (bytes32) {
        bytes32 structHash = keccak256(
            abi.encode(address(this), block.chainid, account, totalAllocation, nonce, expiry)
        );
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", structHash));
    }

    function previewClaimFee(address account, uint256 nonce, uint256 amount) external view override returns (uint256) {
        if (amount == 0) revert ZeroAmount();
        uint256 newTotal = claimedAmounts[account][nonce] + amount;
        return (amount * _bpsForTotal(newTotal)) / 10_000;
    }

    function setSigner(address newSigner) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (newSigner == address(0)) revert ZeroAddress();
        signerAccount = newSigner;
        emit SignerUpdated(newSigner);
    }

    function setFeeCollector(address newCollector) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (newCollector == address(0)) revert ZeroAddress();
        collectorAccount = newCollector;
        emit FeeCollectorUpdated(newCollector);
    }

    function setFeeTiers(
        uint256 newTierOneCap,
        uint256 newTierTwoCap,
        uint16 newTierOneBps,
        uint16 newTierTwoBps,
        uint16 newTierThreeBps
    ) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        _validateTierConfig(newTierOneCap, newTierTwoCap, newTierOneBps, newTierTwoBps, newTierThreeBps);
        firstCap = newTierOneCap;
        secondCap = newTierTwoCap;
        firstBps = newTierOneBps;
        secondBps = newTierTwoBps;
        thirdBps = newTierThreeBps;
        emit FeeTierUpdated(newTierOneCap, newTierTwoCap, newTierOneBps, newTierTwoBps, newTierThreeBps);
    }

    function claim(
        uint256 totalAllocation,
        uint256 nonce,
        uint256 expiry,
        uint256 amount,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external override {
        if (amount == 0) revert ZeroAmount();
        if (block.timestamp > expiry) revert VoucherExpired();

        uint256 alreadyClaimed = claimedAmounts[msg.sender][nonce];
        uint256 newTotal = alreadyClaimed + amount;
        if (newTotal > totalAllocation) revert AllocationExceeded();

        address recovered = ecrecover(voucherDigest(msg.sender, totalAllocation, nonce, expiry), v, r, s);
        if (recovered != signerAccount) revert InvalidSignature();

        claimedAmounts[msg.sender][nonce] = newTotal;

        uint256 feeAmount = (amount * _bpsForTotal(newTotal)) / 10_000;
        uint256 netAmount = amount - feeAmount;

        if (feeAmount != 0) {
            if (!payoutToken.transfer(collectorAccount, feeAmount)) revert TransferFailed();
        }
        if (!payoutToken.transfer(msg.sender, netAmount)) revert TransferFailed();

        emit VoucherClaimed(msg.sender, nonce, amount, feeAmount, netAmount, newTotal);
    }

    function _bpsForTotal(uint256 cumulativeAmount) private view returns (uint16) {
        if (cumulativeAmount <= firstCap) {
            return firstBps;
        }
        if (cumulativeAmount <= secondCap) {
            return secondBps;
        }
        return thirdBps;
    }

    function _validateTierConfig(
        uint256 tierOneCap_,
        uint256 tierTwoCap_,
        uint16 tierOneBps_,
        uint16 tierTwoBps_,
        uint16 tierThreeBps_
    ) private pure {
        if (tierOneCap_ == 0 || tierTwoCap_ <= tierOneCap_) revert BadTierConfig();
        if (tierOneBps_ > 10_000 || tierTwoBps_ > 10_000 || tierThreeBps_ > 10_000) revert BadTierConfig();
    }
}
