// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NoCommitment();
    error CommitmentMismatch();
    error InsufficientFee(uint256 required, uint256 provided);
    error InvalidTier(uint8 tier);
    error TransferFailed();

    event Committed(address indexed minter, bytes32 commitment);
    event Minted(address indexed minter, uint256 indexed tokenId, uint8 tier, uint256 feePaid);

    function commit(bytes32 commitment) external;
    function reveal(bytes32 salt) external payable;
    function feeForTier(uint8 tier) external view returns (uint256);
    function tierOf(uint256 tokenId) external view returns (uint8);
    function ownerOf(uint256 tokenId) external view returns (address);
    function totalMinted() external view returns (uint256);
    function commitmentOf(address minter) external view returns (bytes32);
}
