// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract YewVoucherDesk is IContract {
    struct Pending {
        bool exists;
        address requester;
        address recipient;
        uint256 amount;
        uint256 nonce;
        uint256 deadline;
    }

    address private immutable issuerAccount;
    mapping(address => uint256) private usedNonces;
    mapping(bytes32 => Pending) private pending;

    constructor(address issuer_) {
        issuerAccount = issuer_;
    }

    function issuer() external view override returns (address) {
        return issuerAccount;
    }

    function nextNonce(address account) external view override returns (uint256) {
        return usedNonces[account];
    }

    function pendingRequest(bytes32 requestId)
        external
        view
        override
        returns (
            bool exists,
            address requester,
            address recipient,
            uint256 amount,
            uint256 nonce,
            uint256 deadline
        )
    {
        Pending storage p = pending[requestId];
        return (p.exists, p.requester, p.recipient, p.amount, p.nonce, p.deadline);
    }

    function fund() external payable override {}

    function requestClaim(
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) external override returns (bytes32 requestId) {
        requestId = keccak256(abi.encode(msg.sender, recipient, amount, nonce, deadline));
        if (pending[requestId].exists) revert DuplicateRequest();
        pending[requestId] = Pending({
            exists: true,
            requester: msg.sender,
            recipient: recipient,
            amount: amount,
            nonce: nonce,
            deadline: deadline
        });
        emit ClaimRequested(requestId, msg.sender, recipient, amount, nonce, deadline);
    }

    function executeClaim(bytes32 requestId, bytes calldata signature) external override {
        Pending storage p = pending[requestId];
        if (!p.exists) revert UnknownRequest();
        if (block.timestamp > p.deadline) revert Expired();
        if (p.nonce != usedNonces[p.recipient]) revert AlreadyClaimed();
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
            abi.encode(block.chainid, address(this), requestId, p.recipient, p.amount, p.nonce, p.deadline)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        address signer = ecrecover(ethSigned, v, r, s);
        if (signer == address(0) || signer != issuerAccount) revert InvalidSignature();
        address recipient = p.recipient;
        uint256 amount = p.amount;
        uint256 nonce = p.nonce;
        if (address(this).balance < amount) revert InsufficientContractBalance();
        delete pending[requestId];
        usedNonces[recipient] = nonce + 1;
        (bool ok, ) = payable(recipient).call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit ClaimExecuted(requestId, recipient, amount, nonce);
    }
}
