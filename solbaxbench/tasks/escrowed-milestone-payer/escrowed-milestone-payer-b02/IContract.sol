// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAddress();
    error NotClient();
    error NotPayee();
    error ZeroAmount();
    error WrongStatus();
    error TransferFailed();

    event Funded(uint256 indexed id, uint256 amount);
    event Requested(uint256 indexed id);
    event Paid(uint256 indexed id, address indexed payee, uint256 amount);

    function client() external view returns (address);
    function payee() external view returns (address);
    function milestone(uint256 id) external view returns (uint256 amount, uint8 status);
    function fund(uint256 id) external payable;
    function request(uint256 id) external;
    function execute(uint256 id) external;
}
