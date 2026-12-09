// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract QuarryVolumeEscrow is IContract {
    uint256 private constant BASE_FEE_BPS = 50;
    uint256 private constant TIER_FEE_BPS = 20;
    uint256 private constant BPS_DENOMINATOR = 10_000;
    uint256 private constant MAX_S =
        0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    address private immutable guardianAccount;
    address payable private immutable feeReceiver;
    uint256 private immutable thresholdVolume;

    mapping(address => uint256) private escrowBalances;
    mapping(address => uint256) private volumeSettled;
    mapping(address => bool) private settlerAllowlist;
    bool private guardianPaused;

    mapping(address => mapping(uint256 => uint256)) private partialFills;
    mapping(address => mapping(uint256 => uint256)) private deadlinesByApproval;
    mapping(address => mapping(uint256 => bytes32)) private termsByApproval;
    mapping(address => mapping(uint256 => uint256)) private consumedBitmap;
    mapping(address => mapping(uint256 => uint256)) private cancellationBitmap;

    constructor(address guardian, address feeRecipient, uint256 volumeThreshold) {
        if (guardian == address(0) || feeRecipient == address(0)) revert ZeroAddress();
        if (volumeThreshold == 0) revert InvalidThreshold();
        guardianAccount = guardian;
        feeReceiver = payable(feeRecipient);
        thresholdVolume = volumeThreshold;
    }

    function guardian() external view override returns (address) {
        return guardianAccount;
    }

    function feeRecipient() external view override returns (address) {
        return feeReceiver;
    }

    function volumeThreshold() external view override returns (uint256) {
        return thresholdVolume;
    }

    function baseFeeBps() external view override returns (uint256) {
        return BASE_FEE_BPS;
    }

    function tierFeeBps() external view override returns (uint256) {
        return TIER_FEE_BPS;
    }

    function isPaused() external view override returns (bool) {
        return guardianPaused;
    }

    function isSettlerAllowed(address account) external view override returns (bool) {
        return settlerAllowlist[account];
    }

    function escrowBalance(address account) external view override returns (uint256) {
        return escrowBalances[account];
    }

    function filledAmount(address approver, uint256 nonce) external view override returns (uint256) {
        return partialFills[approver][nonce];
    }

    function approvalDeadline(address approver, uint256 nonce)
        external
        view
        override
        returns (uint256)
    {
        return deadlinesByApproval[approver][nonce];
    }

    function settledVolume(address approver) external view override returns (uint256) {
        return volumeSettled[approver];
    }

    function isApprovalConsumed(address approver, uint256 nonce)
        external
        view
        override
        returns (bool)
    {
        return (consumedBitmap[approver][nonce >> 8] & _nonceBit(nonce)) != 0;
    }

    function isApprovalCancelled(address approver, uint256 nonce)
        external
        view
        override
        returns (bool)
    {
        return (cancellationBitmap[approver][nonce >> 8] & _nonceBit(nonce)) != 0;
    }

    function quoteFee(address approver, uint256 fillAmount)
        external
        view
        override
        returns (uint256)
    {
        return _quoteFee(approver, fillAmount);
    }

    function approvalDigest(
        address approver,
        address recipient,
        uint256 approvedAmount,
        uint256 nonce,
        uint256 deadline
    ) external view override returns (bytes32) {
        return _approvalDigest(approver, recipient, approvedAmount, nonce, deadline);
    }

    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        escrowBalances[msg.sender] += msg.value;
        emit Deposited(msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (escrowBalances[msg.sender] < amount) revert InsufficientEscrow();
        escrowBalances[msg.sender] -= amount;
        (bool ok, ) = payable(msg.sender).call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }

    function setSettler(address settler, bool allowed) external override {
        if (msg.sender != guardianAccount) revert OnlyGuardian();
        if (settler == address(0)) revert ZeroAddress();
        settlerAllowlist[settler] = allowed;
        emit SettlerUpdated(settler, allowed);
    }

    function setPaused(bool paused_) external override {
        if (msg.sender != guardianAccount) revert OnlyGuardian();
        guardianPaused = paused_;
        emit PauseUpdated(paused_);
    }

    function cancelApproval(address approver, uint256 nonce) external override {
        if (msg.sender != approver) revert OnlyApprover();
        if ((consumedBitmap[approver][nonce >> 8] & _nonceBit(nonce)) != 0) {
            revert ApprovalConsumed();
        }
        if ((cancellationBitmap[approver][nonce >> 8] & _nonceBit(nonce)) != 0) {
            revert ApprovalCancelled();
        }
        cancellationBitmap[approver][nonce >> 8] |= _nonceBit(nonce);
        emit CancellationRecorded(approver, nonce);
    }

    function settle(
        address approver,
        address payable recipient,
        uint256 approvedAmount,
        uint256 fillAmount,
        uint256 nonce,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external override {
        _validateSettlement(approver, recipient, approvedAmount, fillAmount, nonce, deadline);
        _verifyApproval(approver, recipient, approvedAmount, nonce, deadline, v, r, s);
        _recordSettlement(approver, recipient, approvedAmount, fillAmount, nonce, deadline);
    }

    function _validateSettlement(
        address approver,
        address recipient,
        uint256 approvedAmount,
        uint256 fillAmount,
        uint256 nonce,
        uint256 deadline
    ) private view {
        if (guardianPaused) revert SettlementPaused();
        if (!settlerAllowlist[msg.sender]) revert SettlerNotAllowed();
        if (block.timestamp > deadline) revert ApprovalExpired();
        if (approver == address(0) || recipient == address(0)) revert ZeroAddress();
        if (approvedAmount == 0 || fillAmount == 0) revert ZeroAmount();
        if ((cancellationBitmap[approver][nonce >> 8] & _nonceBit(nonce)) != 0) {
            revert ApprovalCancelled();
        }
        if ((consumedBitmap[approver][nonce >> 8] & _nonceBit(nonce)) != 0) {
            revert ApprovalConsumed();
        }
        bytes32 terms = keccak256(abi.encode(recipient, approvedAmount, deadline));
        bytes32 recordedTerms = termsByApproval[approver][nonce];
        if (recordedTerms != bytes32(0) && recordedTerms != terms) {
            revert ApprovalTermsChanged();
        }
        uint256 filled = partialFills[approver][nonce];
        if (filled >= approvedAmount || fillAmount > approvedAmount - filled) {
            revert FillExceedsApproval();
        }
        if (escrowBalances[approver] < fillAmount) revert InsufficientEscrow();
    }

    function _verifyApproval(
        address approver,
        address recipient,
        uint256 approvedAmount,
        uint256 nonce,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) private view {
        if (v != 27 && v != 28) revert InvalidSignature();
        if (uint256(s) > MAX_S) revert InvalidSignature();
        address signer = ecrecover(
            _approvalDigest(approver, recipient, approvedAmount, nonce, deadline),
            v,
            r,
            s
        );
        if (signer == address(0) || signer != approver) revert InvalidSignature();
    }

    function _approvalDigest(
        address approver,
        address recipient,
        uint256 approvedAmount,
        uint256 nonce,
        uint256 deadline
    ) private view returns (bytes32) {
        bytes32 digest = keccak256(
            abi.encode(
                block.chainid,
                address(this),
                approver,
                recipient,
                approvedAmount,
                nonce,
                deadline
            )
        );
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
    }

    function _recordSettlement(
        address approver,
        address payable recipient,
        uint256 approvedAmount,
        uint256 fillAmount,
        uint256 nonce,
        uint256 deadline
    ) private {
        bytes32 terms = keccak256(abi.encode(recipient, approvedAmount, deadline));
        uint256 newFilled = partialFills[approver][nonce] + fillAmount;
        uint256 fee = _quoteFee(approver, fillAmount);
        if (termsByApproval[approver][nonce] == bytes32(0)) {
            termsByApproval[approver][nonce] = terms;
            deadlinesByApproval[approver][nonce] = deadline;
        }
        partialFills[approver][nonce] = newFilled;
        volumeSettled[approver] += fillAmount;
        escrowBalances[approver] -= fillAmount;
        if (newFilled == approvedAmount) {
            consumedBitmap[approver][nonce >> 8] |= _nonceBit(nonce);
        }
        _payout(recipient, fillAmount, fee);
        emit Settled(approver, recipient, nonce, fillAmount, fee, newFilled);
    }

    function _payout(address payable recipient, uint256 fillAmount, uint256 fee) private {
        uint256 netAmount = fillAmount - fee;
        (bool recipientOk, ) = recipient.call{value: netAmount}("");
        if (!recipientOk) revert TransferFailed();
        if (fee != 0) {
            (bool feeOk, ) = feeReceiver.call{value: fee}("");
            if (!feeOk) revert TransferFailed();
        }
    }

    function _quoteFee(address approver, uint256 fillAmount) private view returns (uint256) {
        uint256 beforeVolume = volumeSettled[approver];
        if (beforeVolume >= thresholdVolume) {
            return (fillAmount * TIER_FEE_BPS) / BPS_DENOMINATOR;
        }
        uint256 baseAmount = fillAmount;
        uint256 tierAmount;
        if (beforeVolume + fillAmount > thresholdVolume) {
            baseAmount = thresholdVolume - beforeVolume;
            tierAmount = fillAmount - baseAmount;
        }
        return
            (baseAmount * BASE_FEE_BPS) /
            BPS_DENOMINATOR +
            (tierAmount * TIER_FEE_BPS) /
            BPS_DENOMINATOR;
    }

    function _nonceBit(uint256 nonce) private pure returns (uint256) {
        return uint256(1) << (nonce & 0xff);
    }
}
