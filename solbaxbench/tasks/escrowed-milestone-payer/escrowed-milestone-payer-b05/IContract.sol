// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error NotOperator();
    error ZeroPayee();
    error ZeroAmount();
    error AlreadyOpened();
    error UnknownMilestone();
    error AlreadyAccepted();
    error NotPayee();
    error NotAccepted();
    error AlreadyPaid();
    error TransferFailed();

    event OperatorSet(address indexed account);
    event Opened(uint256 indexed id, address indexed payee, uint256 amount);
    event Accepted(uint256 indexed id);
    event Paid(uint256 indexed id, address indexed payee, uint256 amount);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function milestone(uint256 id) external view returns (address payee, uint256 amount, bool accepted, bool paid);
    function setOperator(address account) external;
    function open(uint256 id, address payee) external payable;
    function accept(uint256 id) external;
    function claim(uint256 id) external;
}
