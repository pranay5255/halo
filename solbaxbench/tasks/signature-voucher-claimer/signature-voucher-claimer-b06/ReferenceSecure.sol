// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract SycamoreVoucherBatch is IContract {
    IERC20 private immutable payoutToken;
    address private immutable issuerAccount;
    uint256 private immutable maxAllocation;
    uint256 private claimed;
    mapping(address => uint256) private usedNonces;

    constructor(address token_, address issuer_, uint256 allocationCap_) {
        payoutToken = IERC20(token_);
        issuerAccount = issuer_;
        maxAllocation = allocationCap_;
    }

    function token() external view override returns (address) {
        return address(payoutToken);
    }

    function issuer() external view override returns (address) {
        return issuerAccount;
    }

    function allocationCap() external view override returns (uint256) {
        return maxAllocation;
    }

    function totalClaimed() external view override returns (uint256) {
        return claimed;
    }

    function nextNonce(address account) external view override returns (uint256) {
        return usedNonces[account];
    }

    function fund(uint256 amount) external override {
        bool ok = payoutToken.transferFrom(msg.sender, address(this), amount);
        if (!ok) revert TokenTransferFailed();
    }

    function claimBatch(
        address[] calldata recipients,
        uint256[] calldata amounts,
        uint256[] calldata nonces,
        uint256[] calldata deadlines,
        bytes[] calldata signatures
    ) external override {
        uint256 length = recipients.length;
        if (
            amounts.length != length ||
            nonces.length != length ||
            deadlines.length != length ||
            signatures.length != length
        ) revert LengthMismatch();

        uint256 batchTotal;
        for (uint256 i = 0; i < length; i++) {
            if (block.timestamp > deadlines[i]) revert Expired();
            if (nonces[i] != usedNonces[recipients[i]]) revert NonceUsed();
            _verify(recipients[i], amounts[i], nonces[i], deadlines[i], signatures[i]);
            batchTotal += amounts[i];
        }

        if (claimed + batchTotal > maxAllocation) revert AllocationExceeded();
        if (payoutToken.balanceOf(address(this)) < batchTotal) revert InsufficientTokenBalance();

        claimed += batchTotal;
        for (uint256 i = 0; i < length; i++) {
            usedNonces[recipients[i]] = nonces[i] + 1;
            bool ok = payoutToken.transfer(recipients[i], amounts[i]);
            if (!ok) revert TokenTransferFailed();
            emit BatchEntryClaimed(recipients[i], amounts[i], nonces[i]);
        }
    }

    function _verify(
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline,
        bytes calldata signature
    ) private view {
        if (signature.length != 65) revert InvalidSignature();
        uint8 v = uint8(signature[64]);
        if (v != 27 && v != 28) revert InvalidSignature();

        bytes32 r;
        bytes32 s;
        for (uint256 i = 0; i < 32; i++) {
            r |= (bytes32(signature[i]) >> (i * 8));
            s |= (bytes32(signature[32 + i]) >> (i * 8));
        }

        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) {
            revert InvalidSignature();
        }

        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(this), recipient, amount, nonce, deadline)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        address signer = ecrecover(ethSigned, v, r, s);
        if (signer == address(0) || signer != issuerAccount) revert InvalidSignature();
    }
}
