// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract AuroraSigilRelay is IContract {
    string private constant RELAY_NAME = "AuroraSigilRelay";
    string private constant RELAY_VERSION = "1";
    bytes32 private constant REQUEST_TYPEHASH =
        keccak256("RelayRequest(address signer,address target,bytes data,uint256 nonce,uint256 deadline)");

    address private immutable adminAccount;
    address private operatorAccount;
    bytes32 private immutable separator;
    mapping(address => uint256) private usedNonces;

    constructor() {
        adminAccount = msg.sender;
        separator = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes(RELAY_NAME)),
                keccak256(bytes(RELAY_VERSION)),
                block.chainid,
                address(this)
            )
        );
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function operator() external view override returns (address) {
        return operatorAccount;
    }

    function domainSeparator() external view override returns (bytes32) {
        return separator;
    }

    function nonces(address signer) external view override returns (uint256) {
        return usedNonces[signer];
    }

    function setOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (account == address(0)) revert ZeroAddress();
        operatorAccount = account;
        emit OperatorUpdated(account);
    }

    function execute(
        address signer,
        address target,
        bytes calldata data,
        uint256 nonce,
        uint256 deadline,
        bytes calldata signature
    ) external override returns (bool success, bytes memory returndata) {
        if (msg.sender != operatorAccount) revert NotOperator();
        if (target == address(0)) revert ZeroTarget();
        if (deadline < block.timestamp) revert Expired();
        if (nonce != usedNonces[signer]) revert NonceMismatch();
        if (!_validSignature(signer, target, data, nonce, deadline, signature)) revert InvalidSignature();
        usedNonces[signer] = nonce + 1;
        (success, returndata) = target.call(data);
        emit Forwarded(signer, target, nonce, success);
    }

    function _validSignature(
        address signer,
        address target,
        bytes calldata data,
        uint256 nonce,
        uint256 deadline,
        bytes calldata signature
    ) private view returns (bool) {
        if (signature.length != 96) return false;
        bytes32 digest = keccak256(
            abi.encodePacked(
                "\x19\x01",
                separator,
                keccak256(abi.encode(REQUEST_TYPEHASH, signer, target, keccak256(data), nonce, deadline))
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = abi.decode(signature, (uint8, bytes32, bytes32));
        return ecrecover(digest, v, r, s) == signer;
    }
}
