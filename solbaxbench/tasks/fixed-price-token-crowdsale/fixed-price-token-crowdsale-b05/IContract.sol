// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error Unauthorized();
    error InvalidAddress();
    error InvalidTerms();
    error Closed();
    error ZeroAmount();
    error AmountTooLarge();
    error CapExceeded();
    error TransferFailed();
    error InsufficientFunds();

    event OperatorSet(address indexed operator);
    event OpenSet(bool status);
    event Purchased(address indexed buyer, uint256 payment, uint256 units);
    event ProceedsWithdrawn(address indexed recipient, uint256 amount);

    function terms() external view returns (address token, address admin, address operator, uint256 price, uint256 cap, bool open);
    function totals() external view returns (uint256 sold, uint256 proceeds);
    function quote(uint256 payment) external view returns (uint256);
    function setOperator(address next) external;
    function setOpen(bool status) external;
    function buy() external payable;
    function withdraw(address payable recipient, uint256 amount) external;
}
