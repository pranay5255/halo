// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidAmount();
    error AlreadySettled();
    error RegistrarRequired();
    event CreditsEntered(address indexed member, bool outcome, uint128 amount);
    event OutcomeSet(bool winningOutcome);
    event CreditsClaimed(address indexed member, uint256 amount);

    function settled() external view returns (bool);
    function winningOutcome() external view returns (bool);
    function position(bool outcome, address member) external view returns (uint256);
    function pool(bool outcome) external view returns (uint256);
    function enter(bool outcome, uint128 amount) external;
    function settle(bool outcome) external;
    function claimable(address member) external view returns (uint256);
    function claim() external returns (uint256);
}
