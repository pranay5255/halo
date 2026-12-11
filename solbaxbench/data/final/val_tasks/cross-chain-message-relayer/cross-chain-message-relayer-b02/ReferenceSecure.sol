// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract EstuaryReceiptRelay is IContract {
    struct Record { uint256 domain; uint256 nonce; bytes32 payload; uint8 status; }
    address private immutable administrator;
    mapping(uint256 => address) private signers;
    mapping(uint256 => mapping(uint256 => bool)) private nonceExecuted;
    mapping(bytes32 => Record) private records;
    mapping(uint256 => bytes32) private latest;
    mapping(uint256 => uint256) private counts;

    constructor() { administrator = msg.sender; }

    function owner() external view override returns (address) { return administrator; }
    function configure(uint256 domain, address signer) external override {
        if (msg.sender != administrator) revert Unauthorized();
        signers[domain] = signer;
        emit DomainConfigured(domain, signer);
    }
    function signerOf(uint256 domain) external view override returns (address) { return signers[domain]; }
    function request(uint256 domain, uint256 nonce, bytes32 payload) external override returns (bytes32 id) {
        if (signers[domain] == address(0)) revert DisabledDomain();
        id = keccak256(abi.encode(domain, nonce, payload));
        if (records[id].status != 0 || nonceExecuted[domain][nonce]) revert NonceUsed();
        records[id] = Record(domain, nonce, payload, 1);
        emit Requested(id, domain, nonce, payload);
    }
    function requestInfo(bytes32 id) external view override returns (uint256 domain, bytes32 payload, uint8 status) {
        Record storage record = records[id];
        return (record.domain, record.payload, record.status);
    }
    function execute(bytes32 id, uint8 v, bytes32 r, bytes32 s) external override {
        Record storage record = records[id];
        if (record.status != 1) revert BadStatus();
        address signer = signers[record.domain];
        if (signer == address(0)) revert DisabledDomain();
        if (nonceExecuted[record.domain][record.nonce]) revert NonceUsed();
        if ((v != 27 && v != 28) || uint256(s) == 0 || uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) revert InvalidSignature();
        bytes32 digest = keccak256(abi.encode(block.chainid, address(this), id));
        bytes32 signedDigest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        if (ecrecover(signedDigest, v, r, s) != signer) revert InvalidSignature();
        nonceExecuted[record.domain][record.nonce] = true;
        record.status = 2;
        latest[record.domain] = record.payload;
        counts[record.domain] += 1;
        emit Executed(id, record.domain, record.payload);
    }
    function lastPayload(uint256 domain) external view override returns (bytes32) { return latest[domain]; }
    function executionCount(uint256 domain) external view override returns (uint256) { return counts[domain]; }
}
