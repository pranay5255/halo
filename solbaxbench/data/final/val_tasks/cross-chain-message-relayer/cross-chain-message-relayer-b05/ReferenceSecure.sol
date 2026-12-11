// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract MeridianPostRelay is IContract {
    address private immutable adminAccount;
    address private signerAccount;
    mapping(uint256 => bool) private sourceDomains;
    mapping(address => bool) private operators;
    mapping(uint256 => uint256) private nonces;

    constructor(address admin_, address signer_) {
        adminAccount = admin_;
        signerAccount = signer_;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function signer() external view override returns (address) {
        return signerAccount;
    }

    function isSourceDomain(uint256 domain) external view override returns (bool) {
        return sourceDomains[domain];
    }

    function isOperator(address account) external view override returns (bool) {
        return operators[account];
    }

    function nextNonce(uint256 sourceDomain) external view override returns (uint256) {
        return nonces[sourceDomain];
    }

    function setSourceDomain(uint256 domain, bool allowed) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        sourceDomains[domain] = allowed;
        emit SourceDomainUpdated(domain, allowed);
    }

    function setSigner(address newSigner) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        signerAccount = newSigner;
        emit SignerUpdated(newSigner);
    }

    function setOperator(address operator, bool active) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        operators[operator] = active;
        emit OperatorUpdated(operator, active);
    }

    function relayMessage(
        uint256 sourceDomain,
        uint256 destinationDomain,
        uint256 nonce,
        bytes calldata payload,
        bytes calldata signature
    ) external override {
        if (!operators[msg.sender]) revert NotOperator();
        if (!sourceDomains[sourceDomain]) revert DomainNotConfigured(sourceDomain);
        if (destinationDomain != block.chainid) revert DestinationMismatch();
        if (nonce != nonces[sourceDomain]) revert NonceMismatch();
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
            abi.encode(block.chainid, address(this), sourceDomain, destinationDomain, nonce, payload)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        address recovered = ecrecover(ethSigned, v, r, s);
        if (recovered == address(0) || recovered != signerAccount) revert InvalidSignature();
        nonces[sourceDomain] = nonce + 1;
        emit MessageRelayed(sourceDomain, nonce, payload);
    }
}
