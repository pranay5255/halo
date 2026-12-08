// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error RegistrarRequired();
    error InvalidCheckpoint();
    error InvalidClaim();
    event CreditsClaimed(uint256 checkpoint, uint256 amount);
    function checkpoint() external view returns (uint256);
    function allocation() external view returns (uint256);
    function claimed() external view returns (uint256);
    function claimable() external view returns (uint256);
    function advance(uint256 next) external;
    function claim(uint128 amount) external;
    function destination() external view returns (address);
    function setDestination(address account) external;
}
