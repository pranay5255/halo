// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IPriceFeed {
    function latestRoundData() external view returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

interface IContract {
    error ZeroAmount();
    error Unauthorized();
    error MilestoneAlreadyRecorded();
    error MilestoneNotMet();
    error InvalidPrice();
    error StalePrice();
    error InsufficientCollateral();
    error ExcessiveRepayment();
    error TransferFailed();
    event Deposited(address indexed account, uint256 amount);
    event MilestoneRecorded(uint256 indexed milestoneId);
    event Borrowed(address indexed account, uint256 indexed milestoneId, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    function collateralToken() external view returns (address);
    function priceFeed() external view returns (address);
    function recorder() external view returns (address);
    function maxPriceAge() external view returns (uint256);
    function collateralOf(address account) external view returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function milestoneMet(uint256 milestoneId) external view returns (bool);
    function deposit(uint256 amount) external;
    function recordMilestone(uint256 milestoneId) external;
    function borrow(uint256 milestoneId, uint256 amount) external;
    function repay(uint256 amount) external;
}
