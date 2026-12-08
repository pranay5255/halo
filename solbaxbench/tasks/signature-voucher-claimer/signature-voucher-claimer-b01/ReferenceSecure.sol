// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract VoucherClaimer is IContract {
    address private immutable issuerAccount;
    mapping(address => uint256) private usedNonces;

    constructor(address issuer_) {
        issuerAccount = issuer_;
    }

    function issuer() external view override returns (address) {
        return issuerAccount;
    }

    function nextNonce(address account) external view override returns (uint256) {
        return usedNonces[account];
    }

    function fund() external payable override {}

    function claim(
        address payable recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline,
        bytes calldata signature
    ) external override {
        if (block.timestamp > deadline) revert Expired();
        if (nonce != usedNonces[recipient]) revert AlreadyClaimed();
        if (signature.length != 65) revert InvalidSignature();
        uint8 v = uint8(signature[64]);
        if (v != 27 && v != 28) revert InvalidSignature();
        bytes32 r;
        bytes32 s;
        for (uint256 i = 0; i < 32; i++) {
            r = r | (bytes32(signature[i]) >> (i * 8));
            s = s | (bytes32(signature[32 + i]) >> (i * 8));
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
        usedNonces[recipient] = nonce + 1;
        if (address(this).balance < amount) revert InsufficientContractBalance();
        (bool ok, ) = recipient.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Claimed(recipient, amount, nonce);
    }
}
