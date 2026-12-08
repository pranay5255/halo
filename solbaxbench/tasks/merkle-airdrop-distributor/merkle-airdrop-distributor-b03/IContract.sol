// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error NotAdmin();
    error AlreadyClaimed();
    error InvalidProof();
    error ZeroAddress();
    error BadTierConfig();
    error TransferFailed();

    event Claimed(address indexed account, uint256 grossAmount, uint256 feeAmount, uint256 netAmount, uint8 tier);
    event FeeCollectorUpdated(address indexed newCollector);
    event FeeTiersUpdated(uint256 thresholdOne, uint256 feeBpsOne, uint256 thresholdTwo, uint256 feeBpsTwo, uint256 feeBpsThree);

    function admin() external view returns (address);
    function token() external view returns (IERC20);
    function merkleRoot() external view returns (bytes32);
    function feeCollector() external view returns (address);
    function thresholdOne() external view returns (uint256);
    function thresholdTwo() external view returns (uint256);
    function feeBpsOne() external view returns (uint256);
    function feeBpsTwo() external view returns (uint256);
    function feeBpsThree() external view returns (uint256);
    function totalClaimed() external view returns (uint256);
    function hasClaimed(address account) external view returns (bool);
    function feeFor(uint256 amount) external view returns (uint256 feeAmount, uint8 tier);
    function quoteNetClaim(uint256 amount) external view returns (uint256);
    function setFeeCollector(address newCollector) external;
    function setFeeTiers(uint256 newThresholdOne, uint256 newFeeBpsOne, uint256 newThresholdTwo, uint256 newFeeBpsTwo, uint256 newFeeBpsThree) external;
    function claim(uint256 amount, bytes32[] calldata proof) external;
}
