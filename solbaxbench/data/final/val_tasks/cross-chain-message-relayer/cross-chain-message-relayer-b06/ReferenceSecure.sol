// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract CairnMessageRelay is IContract {
    bytes32 private constant _MESSAGE_TYPEHASH =
        keccak256("CairnMessage(uint32 sourceDomain,uint64 nonce,address recipient,uint256 amount,bytes payload,address verifyingContract)");
    uint256 private constant _MAX_BATCH = 32;

    address private _owner;
    mapping(uint32 => address) private _verifiers;
    mapping(uint32 => mapping(uint64 => bool)) private _usedNonces;
    mapping(address => uint256) private _pending;

    constructor() {
        _owner = msg.sender;
    }

    modifier onlyOwner() {
        if (msg.sender != _owner) revert Unauthorized();
        _;
    }

    function owner() external view override returns (address) {
        return _owner;
    }

    function maxBatchSize() external view override returns (uint256) {
        return _MAX_BATCH;
    }

    function verifierOf(uint32 sourceDomain) external view override returns (address) {
        return _verifiers[sourceDomain];
    }

    function isNonceUsed(uint32 sourceDomain, uint64 nonce) external view override returns (bool) {
        return _usedNonces[sourceDomain][nonce];
    }

    function pendingOf(address account) external view override returns (uint256) {
        return _pending[account];
    }

    function setDomainVerifier(uint32 sourceDomain, address verifier) external override onlyOwner {
        if (verifier == address(0)) revert ZeroAddress();
        _verifiers[sourceDomain] = verifier;
        emit DomainVerifierSet(sourceDomain, verifier);
    }

    function relayBatch(Message[] calldata messages) external payable override {
        if (messages.length == 0) revert EmptyBatch();
        if (messages.length > _MAX_BATCH) revert BatchTooLarge();

        uint256 total;
        for (uint256 i = 0; i < messages.length; i++) {
            total += messages[i].amount;
        }
        if (msg.value != total) revert IncorrectValue(total, msg.value);

        for (uint256 i = 0; i < messages.length; i++) {
            Message calldata m = messages[i];
            address verifier = _verifiers[m.sourceDomain];
            if (verifier == address(0)) revert UnknownDomain(m.sourceDomain);
            if (_usedNonces[m.sourceDomain][m.nonce]) revert NonceAlreadyUsed(m.sourceDomain, m.nonce);
            if (!_validSignature(m, verifier)) revert InvalidSignature();
            _usedNonces[m.sourceDomain][m.nonce] = true;

            (bool ok, ) = m.recipient.call{value: m.amount}("");
            if (ok) {
                emit MessageRelayed(i, m.sourceDomain, m.nonce, m.recipient, m.amount);
            } else {
                _pending[m.recipient] += m.amount;
                emit DeliveryFailed(i, m.recipient, m.amount);
            }
        }
    }

    function withdrawPending() external override {
        uint256 amount = _pending[msg.sender];
        if (amount == 0) revert NothingToWithdraw();
        _pending[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit PendingWithdrawn(msg.sender, amount);
    }

    function _validSignature(Message calldata m, address verifier) private view returns (bool) {
        bytes32 structHash = keccak256(
            abi.encode(_MESSAGE_TYPEHASH, m.sourceDomain, m.nonce, m.recipient, m.amount, keccak256(m.payload), address(this))
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", structHash));
        if (m.signature.length != 96) return false;
        (bytes32 r, bytes32 s, uint8 v) = abi.decode(m.signature, (bytes32, bytes32, uint8));
        address signer = ecrecover(digest, v, r, s);
        return signer != address(0) && signer == verifier;
    }
}
