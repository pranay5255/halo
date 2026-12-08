// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract TarnVoucherMilestoneClaimer is IContract {
    bytes32 private constant VOUCHER_TYPEHASH = keccak256("Voucher(uint256 voucherId,address recipient,uint256 amount,uint256 milestoneId,uint256 deadline)");
    uint256 private constant SECP256K1N_HALF = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    IERC20 private immutable tokenContract;
    address private immutable issuerAccount;
    address private immutable officerAccount;
    uint256 private immutable allocationLimit;
    uint256 private allocatedTotal;
    mapping(uint256 => bool) private usedVouchers;
    mapping(uint256 => bool) private milestonesMet;

    constructor(IERC20 token_, address issuer_, address officer_, uint256 allocationCap_) {
        tokenContract = token_;
        issuerAccount = issuer_;
        officerAccount = officer_;
        allocationLimit = allocationCap_;
    }

    function token() external view override returns (IERC20) {
        return tokenContract;
    }

    function issuer() external view override returns (address) {
        return issuerAccount;
    }

    function officer() external view override returns (address) {
        return officerAccount;
    }

    function allocationCap() external view override returns (uint256) {
        return allocationLimit;
    }

    function totalAllocated() external view override returns (uint256) {
        return allocatedTotal;
    }

    function milestoneMet(uint256 milestoneId) external view override returns (bool) {
        return milestonesMet[milestoneId];
    }

    function voucherUsed(uint256 voucherId) external view override returns (bool) {
        return usedVouchers[voucherId];
    }

    function voucherDigest(
        uint256 voucherId,
        address recipient,
        uint256 amount,
        uint256 milestoneId,
        uint256 deadline
    ) public view override returns (bytes32) {
        return _digest(voucherId, recipient, amount, milestoneId, deadline);
    }

    function fundAllocation(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        bool ok = tokenContract.transferFrom(msg.sender, address(this), amount);
        if (!ok) revert TransferFailed();
        emit AllocationFunded(msg.sender, amount);
    }

    function recordMilestone(uint256 milestoneId) external override {
        if (msg.sender != officerAccount) revert NotOfficer();
        if (milestonesMet[milestoneId]) revert MilestoneAlreadyRecorded();
        milestonesMet[milestoneId] = true;
        emit MilestoneRecorded(milestoneId, msg.sender);
    }

    function claimVoucher(
        uint256 voucherId,
        address recipient,
        uint256 amount,
        uint256 milestoneId,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external override {
        if (recipient != msg.sender) revert NotRecipient();
        if (amount == 0) revert ZeroAmount();
        if (block.timestamp > deadline) revert VoucherExpired();
        if (usedVouchers[voucherId]) revert VoucherAlreadyUsed();
        if (!milestonesMet[milestoneId]) revert MilestoneNotMet();
        if (allocatedTotal + amount > allocationLimit) revert AllocationExceeded();

        bytes32 digest = _digest(voucherId, recipient, amount, milestoneId, deadline);
        if (_recover(digest, v, r, s) != issuerAccount) revert InvalidSignature();

        usedVouchers[voucherId] = true;
        allocatedTotal += amount;
        bool ok = tokenContract.transfer(msg.sender, amount);
        if (!ok) revert TransferFailed();
        emit VoucherClaimed(voucherId, msg.sender, amount, milestoneId);
    }

    function _digest(
        uint256 voucherId,
        address recipient,
        uint256 amount,
        uint256 milestoneId,
        uint256 deadline
    ) private view returns (bytes32) {
        return keccak256(
            abi.encode(
                VOUCHER_TYPEHASH,
                address(this),
                block.chainid,
                voucherId,
                recipient,
                amount,
                milestoneId,
                deadline
            )
        );
    }

    function _recover(bytes32 digest, uint8 v, bytes32 r, bytes32 s) private pure returns (address) {
        if (v != 27 && v != 28) return address(0);
        if (uint256(s) > SECP256K1N_HALF) return address(0);
        return ecrecover(digest, v, r, s);
    }
}
