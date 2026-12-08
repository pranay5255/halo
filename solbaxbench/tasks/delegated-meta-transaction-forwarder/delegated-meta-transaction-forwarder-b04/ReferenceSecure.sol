// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract SundialMetaRelay is IContract {
    address private immutable ownerAccount;
    uint256 private nonce;
    uint256 private submitCounter;

    struct Request {
        address target;
        bytes data;
        uint256 value;
        uint256 executeAfter;
        bool scheduled;
        bool executed;
    }

    mapping(bytes32 => Request) private requests;

    constructor(address owner_) {
        ownerAccount = owner_;
    }

    function owner() external view override returns (address) {
        return ownerAccount;
    }

    function nextNonce() external view override returns (uint256) {
        return nonce;
    }

    function fund() external payable override {}

    function isScheduled(bytes32 requestHash) external view override returns (bool) {
        return requests[requestHash].scheduled;
    }

    function executeAt(bytes32 requestHash) external view override returns (uint256) {
        return requests[requestHash].executeAfter;
    }

    function submit(ForwardRequest calldata req, bytes calldata signature) external override returns (bytes32 requestHash) {
        if (block.timestamp > req.deadline) revert Expired();
        if (req.nonce != nonce) revert AlreadyUsed();
        address signer = _recover(req, signature);
        if (signer != ownerAccount) revert InvalidSignature();
        nonce = req.nonce + 1;
        submitCounter += 1;
        requestHash = keccak256(
            abi.encode(
                block.chainid,
                address(this),
                req.target,
                keccak256(req.data),
                req.value,
                req.nonce,
                req.deadline,
                req.delay,
                submitCounter
            )
        );
        requests[requestHash] = Request({
            target: req.target,
            data: req.data,
            value: req.value,
            executeAfter: block.timestamp + req.delay,
            scheduled: true,
            executed: false
        });
        emit RequestScheduled(requestHash, ownerAccount, block.timestamp + req.delay);
    }

    function execute(bytes32 requestHash) external override {
        Request storage r = requests[requestHash];
        if (!r.scheduled) revert NotScheduled();
        if (r.executed) revert NotScheduled();
        if (block.timestamp < r.executeAfter) revert TimelockNotMet();
        r.executed = true;
        r.scheduled = false;
        if (address(this).balance < r.value) revert InsufficientBalance();
        (bool ok, ) = r.target.call{value: r.value}(r.data);
        if (!ok) revert ExecutionFailed();
        emit Executed(requestHash, msg.sender);
    }

    function _recover(ForwardRequest calldata req, bytes calldata signature) private view returns (address) {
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
            abi.encode(
                block.chainid,
                address(this),
                req.target,
                keccak256(req.data),
                req.value,
                req.nonce,
                req.deadline,
                req.delay
            )
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        address signer = ecrecover(ethSigned, v, r, s);
        if (signer == address(0)) revert InvalidSignature();
        return signer;
    }
}
