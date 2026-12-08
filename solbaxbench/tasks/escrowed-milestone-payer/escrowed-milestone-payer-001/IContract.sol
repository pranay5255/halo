// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ApproverRequired();
    error ZeroRelease();
    error InsufficientCredits();

    event CreditsReleased(uint256 amount, uint256 releasedTotal);

    function approver() external view returns (address);
    function allocation() external view returns (uint256);
    function released() external view returns (uint256);
    function available() external view returns (uint256);
    function release(uint256 amount) external;
}
