// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract PalisadeBatchWallet is IContract {
    uint256 private constant HALF_ORDER =
        0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    mapping(address => bool) private signerStatus;
    mapping(uint256 => bool) private consumed;
    uint256 private signerTotal;
    uint256 private approvalThreshold;

    constructor(address[] memory signers_, uint256 threshold_) payable {
        if (threshold_ == 0 || threshold_ > signers_.length) revert BadThreshold();
        for (uint256 i = 0; i < signers_.length; i++) {
            address signer = signers_[i];
            if (signer == address(0)) revert ZeroAddressSigner();
            if (signerStatus[signer]) revert DuplicateSigner();
            signerStatus[signer] = true;
        }
        signerTotal = signers_.length;
        approvalThreshold = threshold_;
    }

    function signerCount() external view override returns (uint256) {
        return signerTotal;
    }

    function threshold() external view override returns (uint256) {
        return approvalThreshold;
    }

    function isSigner(address account) external view override returns (bool) {
        return signerStatus[account];
    }

    function nonceConsumed(uint256 batchNonce) external view override returns (bool) {
        return consumed[batchNonce];
    }

    function fund() external payable override {
        emit Funded(msg.sender, msg.value);
    }

    function executeBatch(
        address[] calldata targets,
        uint256[] calldata values,
        bytes[] calldata payloads,
        uint256 batchNonce,
        uint256 deadline,
        bytes[] calldata signatures
    ) external override {
        if (targets.length != values.length || targets.length != payloads.length) revert LengthMismatch();
        if (block.timestamp > deadline) revert Expired();
        if (consumed[batchNonce]) revert NonceAlreadyUsed();
        if (signatures.length != approvalThreshold) revert WrongApprovalCount();

        bytes32 ethSigned = _approvedDigest(targets, values, payloads, batchNonce, deadline);
        _checkApprovals(ethSigned, signatures);

        consumed[batchNonce] = true;
        _executeEntries(targets, values, payloads);

        emit BatchExecuted(batchNonce, msg.sender);
    }

    function _approvedDigest(
        address[] calldata targets,
        uint256[] calldata values,
        bytes[] calldata payloads,
        uint256 batchNonce,
        uint256 deadline
    ) private view returns (bytes32) {
        bytes32[] memory payloadHashes = new bytes32[](payloads.length);
        for (uint256 i = 0; i < payloads.length; i++) {
            payloadHashes[i] = keccak256(payloads[i]);
        }

        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(this), batchNonce, deadline, targets, values, payloadHashes)
        );
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
    }

    function _checkApprovals(bytes32 ethSigned, bytes[] calldata signatures) private view {
        address[] memory seen = new address[](signatures.length);
        for (uint256 i = 0; i < signatures.length; i++) {
            address recovered = _recover(ethSigned, signatures[i]);
            if (!signerStatus[recovered]) revert InvalidApproval();
            for (uint256 j = 0; j < i; j++) {
                if (seen[j] == recovered) revert InvalidApproval();
            }
            seen[i] = recovered;
        }
    }

    function _executeEntries(
        address[] calldata targets,
        uint256[] calldata values,
        bytes[] calldata payloads
    ) private {
        for (uint256 i = 0; i < targets.length; i++) {
            address target = targets[i];
            uint256 value = values[i];
            bytes calldata payload = payloads[i];
            (bool ok, ) = target.call{value: value}(payload);
            if (!ok) revert CallFailed(i);
            emit EntryExecuted(i, target, value, payload);
        }
    }

    function _recover(bytes32 ethSigned, bytes calldata signature) private pure returns (address signer) {
        if (signature.length != 65) revert InvalidApproval();

        uint256 rNum;
        uint256 sNum;
        for (uint256 i = 0; i < 32; i++) {
            rNum = (rNum << 8) | uint8(signature[i]);
            sNum = (sNum << 8) | uint8(signature[32 + i]);
        }
        uint8 v = uint8(signature[64]);
        if (v != 27 && v != 28) revert InvalidApproval();
        if (sNum > HALF_ORDER) revert InvalidApproval();

        signer = ecrecover(ethSigned, v, bytes32(rNum), bytes32(sNum));
        if (signer == address(0)) revert InvalidApproval();
    }
}
