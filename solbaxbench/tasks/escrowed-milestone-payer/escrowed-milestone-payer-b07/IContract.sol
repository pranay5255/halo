// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error InvalidAddress();
    error AlreadyExists();
    error ZeroAmount();
    error NotFound();
    error Unauthorized();
    error InvalidState();
    error InvalidQuote();
    error TransferFailed();

    event Created(uint256 indexed id, address indexed payer, address indexed beneficiary, uint256 deposit, uint256 units);
    event Accepted(uint256 indexed id, uint256 amount);
    event Paid(uint256 indexed id, address indexed beneficiary, uint256 amount);
    event Refunded(uint256 indexed id, address indexed payer, uint256 amount);

    function create(uint256 id, address beneficiary, uint256 units) external payable;
    function accept(uint256 id) external;
    function claim(uint256 id) external;
    function refund(uint256 id) external;
    function milestone(uint256 id) external view returns (address payer, address beneficiary, uint256 deposit, uint256 units, uint256 amount, bool accepted, bool paid, bool refunded);
}
