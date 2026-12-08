// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error Unauthorized();
    error ZeroAddress();
    error ZeroAmount();
    error AlreadyExists();
    error NotFound();
    error AlreadyAccepted();
    error NotAccepted();
    error AlreadyPaid();
    error TransferFailed();

    event OperatorSet(address indexed operator);
    event Funded(uint256 indexed id, address indexed beneficiary, uint256 amount);
    event Accepted(uint256 indexed id);
    event Collected(uint256 indexed id, address indexed beneficiary, uint256 amount);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function setOperator(address next) external;
    function fund(uint256 id, address beneficiary) external payable;
    function accept(uint256 id) external;
    function collect(uint256 id) external;
    function milestone(uint256 id) external view returns (address beneficiary, uint256 amount, bool accepted, bool paid);
}
