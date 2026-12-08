// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract AuroraBatchRelay is IContract {
    address private immutable signerAccount;
    mapping(address => uint256) private usedNonces;

    constructor(address signer_) {
        signerAccount = signer_;
    }

    function signer() external view override returns (address) {
        return signerAccount;
    }

    function nextNonce(address account) external view override returns (uint256) {
        return usedNonces[account];
    }

    function fund() external payable override {}

    function executeBatch(
        address[] calldata recipients,
        uint256[] calldata amounts,
        uint256[] calldata nonces,
        uint256[] calldata deadlines,
        bytes[] calldata signatures
    ) external override {
        uint256 count = recipients.length;
        if (
            amounts.length != count ||
            nonces.length != count ||
            deadlines.length != count ||
            signatures.length != count
        ) revert LengthMismatch();

        for (uint256 i = 0; i < count; i++) {
            address recipient = recipients[i];
            uint256 amount = amounts[i];
            uint256 nonce = nonces[i];
            uint256 deadline = deadlines[i];
            bytes calldata signature = signatures[i];

            if (block.timestamp >= deadline) revert Expired();
            if (nonce != usedNonces[recipient]) revert AlreadyUsedNonce();
            if (signature.length != 65) revert InvalidSignature();
            uint8 v = uint8(signature[64]);
            if (v != 27 && v != 28) revert InvalidSignature();
            bytes32 r;
            bytes32 s;
            for (uint256 j = 0; j < 32; j++) {
                r = r | (bytes32(signature[j]) >> (j * 8));
                s = s | (bytes32(signature[32 + j]) >> (j * 8));
            }
            if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) {
                revert InvalidSignature();
            }
            bytes32 digest = keccak256(
                abi.encode(block.chainid, address(this), recipient, amount, nonce, deadline)
            );
            bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
            address recovered = ecrecover(ethSigned, v, r, s);
            if (recovered == address(0) || recovered != signerAccount) revert InvalidSignature();

            usedNonces[recipient] = nonce + 1;
            if (address(this).balance < amount) revert InsufficientContractBalance();
            (bool ok, ) = payable(recipient).call{value: amount}("");
            if (!ok) revert TransferFailed();
            emit EntryExecuted(recipient, amount, nonce);
        }

        emit BatchExecuted(count);
    }
}
