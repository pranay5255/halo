// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error NotOwner();
    error NotBeneficiary();
    error ZeroAddress();
    error ZeroDuration();
    error NothingClaimable();
    error TransferFailed();
    error InvalidFeeBps();
    error InvalidTierOrder();
    error TierIndexOutOfBounds();

    event FeeCollectorUpdated(address indexed newCollector);
    event FeeTierUpdated(uint256 indexed index, uint256 minClaimed, uint16 feeBps);
    event Claimed(address indexed caller, uint256 grossAmount, uint256 feeAmount, uint256 netAmount);

    function owner() external view returns (address);
    function token() external view returns (address);
    function beneficiary() external view returns (address);
    function feeCollector() external view returns (address);
    function vestingStart() external view returns (uint64);
    function vestingDuration() external view returns (uint64);
    function allocation() external view returns (uint256);
    function claimed() external view returns (uint256);
    function feeTierCount() external pure returns (uint256);
    function feeTier(uint256 index) external view returns (uint256 minClaimed, uint16 feeBps);
    function claimableAt(uint256 timestamp) external view returns (uint256 grossAmount, uint256 feeAmount, uint256 netAmount);
    function setFeeCollector(address newCollector) external;
    function setFeeTier(uint256 index, uint256 minClaimed, uint16 feeBps) external;
    function claim() external returns (uint256 grossAmount, uint256 feeAmount, uint256 netAmount);
}
