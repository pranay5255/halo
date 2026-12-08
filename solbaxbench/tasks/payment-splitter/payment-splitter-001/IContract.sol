// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidWeights();
    event CreditsAllocated(uint256 left, uint256 right, uint256 residual);

    function leftCredits() external view returns (uint256);
    function rightCredits() external view returns (uint256);
    function remainder() external view returns (uint256);
    function totalDeposited() external view returns (uint256);
    function recordDeposit(uint128 amount) external;
}
