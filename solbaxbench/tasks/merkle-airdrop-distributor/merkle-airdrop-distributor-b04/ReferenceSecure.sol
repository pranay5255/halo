// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract MyrtleAllocationDesk is IContract {
    address private immutable administrator;
    address private currentOperator;
    address private immutable asset;
    bytes32 private immutable commitment;
    uint256 private immutable limit;
    uint256 private total;
    mapping(uint64 => bool) private used;

    constructor(address token_, address admin_, address operator_, bytes32 root_, uint256 allocation_) {
        if (token_ == address(0) || admin_ == address(0) || operator_ == address(0) || root_ == bytes32(0) || allocation_ == 0) revert InvalidSetup();
        asset = token_;
        administrator = admin_;
        currentOperator = operator_;
        commitment = root_;
        limit = allocation_;
    }

    function setOperator(address newOperator) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (newOperator == address(0)) revert InvalidSetup();
        currentOperator = newOperator;
        emit OperatorChanged(newOperator);
    }

    function distribute(uint256 index, address account, uint256 amount, bytes32[] calldata proof) external override {
        if (msg.sender != currentOperator) revert Unauthorized();
        if (index > type(uint64).max) revert IndexOutOfRange();
        if (account == address(0) || amount == 0) revert InvalidClaim();
        uint64 key = uint64(index);
        if (used[key]) revert AlreadyClaimed();
        bytes32 hash = keccak256(abi.encode(index, account, amount));
        for (uint256 i = 0; i < proof.length; i++) {
            bytes32 sibling = proof[i];
            hash = hash < sibling ? keccak256(abi.encodePacked(hash, sibling)) : keccak256(abi.encodePacked(sibling, hash));
        }
        if (hash != commitment) revert InvalidProof();
        if (amount > limit - total) revert AllocationExceeded();
        used[key] = true;
        total += amount;
        if (!IERC20(asset).transfer(account, amount)) revert TransferFailed();
        emit Distributed(index, account, amount);
    }

    function admin() external view override returns (address) { return administrator; }
    function operator() external view override returns (address) { return currentOperator; }
    function token() external view override returns (address) { return asset; }
    function root() external view override returns (bytes32) { return commitment; }
    function allocation() external view override returns (uint256) { return limit; }
    function distributed() external view override returns (uint256) { return total; }
    function claimed(uint64 index) external view override returns (bool) { return used[index]; }
}
