// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error LengthMismatch();
    error EmptyBatch();
    error AlreadyClaimed(uint256 index);
    error InvalidProof(uint256 index);
    error TransferFailed();

    event ClaimedBatch(address indexed caller, address indexed account, uint256 entryCount, uint256 totalAmount);

    function claimMany(
        address account,
        uint256[] calldata indices,
        uint256[] calldata amounts,
        bytes32[][] calldata proofs
    ) external;

    function isClaimed(uint256 index) external view returns (bool);
    function claimedWord(uint256 wordIndex) external view returns (uint256);
    function merkleRoot() external view returns (bytes32);
    function token() external view returns (IERC20);
}
