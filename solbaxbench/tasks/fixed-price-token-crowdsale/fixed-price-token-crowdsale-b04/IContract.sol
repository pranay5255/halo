// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20SaleToken {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidConfig();
    error NotAdmin();
    error NotOperator();
    error SaleClosed();
    error ZeroAmount();
    error CapExceeded();
    error IncorrectPayment();
    error TokenTransferFailed();
    error InvalidRecipient();
    error PaymentFailed();

    event OperatorSet(address indexed account);
    event SaleStateSet(bool open);
    event Purchased(address indexed buyer, uint256 amount, uint256 paid);
    event Withdrawn(address indexed to, uint256 amount);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function token() external view returns (address);
    function price() external view returns (uint256);
    function cap() external view returns (uint256);
    function sold() external view returns (uint256);
    function isOpen() external view returns (bool);
    function setOperator(address account) external;
    function setOpen(bool open) external;
    function buy(uint256 amount) external payable;
    function withdraw(address payable to) external;
}
