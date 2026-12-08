// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract FoxgloveQuorumWallet is IContract {
    address private immutable firstAdmin;
    address private immutable secondAdmin;
    address private currentOperator;
    uint256 private nonceValue;

    constructor(address first, address second, address initialOperator) {
        if (first == address(0) || second == address(0) || first == second || initialOperator == address(0)) revert InvalidAddress();
        firstAdmin = first;
        secondAdmin = second;
        currentOperator = initialOperator;
    }

    function adminOne() external view override returns (address) { return firstAdmin; }
    function adminTwo() external view override returns (address) { return secondAdmin; }
    function operator() external view override returns (address) { return currentOperator; }
    function nextNonce() external view override returns (uint256) { return nonceValue; }

    function setOperator(address replacement) external override {
        if (msg.sender != firstAdmin && msg.sender != secondAdmin) revert NotAdmin();
        if (replacement == address(0)) revert InvalidAddress();
        address previous = currentOperator;
        currentOperator = replacement;
        emit OperatorChanged(previous, replacement);
    }

    function fund() external payable override { emit Funded(msg.sender, msg.value); }

    function digest(address to, uint256 amount, uint256 nonce) external view override returns (bytes32) {
        return makeDigest(to, amount, nonce);
    }

    function makeDigest(address to, uint256 amount, uint256 nonce) private view returns (bytes32) {
        bytes32 payload = keccak256(abi.encode(block.chainid, address(this), to, amount, nonce));
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", payload));
    }

    function recover(bytes32 hash, bytes calldata signature) private pure returns (address) {
        if (signature.length != 65) revert InvalidSignature();
        bytes32 r;
        bytes32 s;
        for (uint256 i = 0; i < 32; ++i) {
            r |= bytes32(signature[i]) >> (i * 8);
            s |= bytes32(signature[i + 32]) >> (i * 8);
        }
        uint8 v = uint8(signature[64]);
        if ((v != 27 && v != 28) || uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) revert InvalidSignature();
        address signer = ecrecover(hash, v, r, s);
        if (signer == address(0)) revert InvalidSignature();
        return signer;
    }

    function execute(address payable to, uint256 amount, uint256 nonce, bytes calldata first, bytes calldata second) external override {
        if (msg.sender != currentOperator) revert NotOperator();
        if (nonce != nonceValue) revert InvalidNonce();
        bytes32 hash = makeDigest(to, amount, nonce);
        if (recover(hash, first) != firstAdmin || recover(hash, second) != secondAdmin) revert InvalidSignature();
        if (address(this).balance < amount) revert InsufficientBalance();
        nonceValue = nonce + 1;
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Executed(to, amount, nonce);
    }
}
