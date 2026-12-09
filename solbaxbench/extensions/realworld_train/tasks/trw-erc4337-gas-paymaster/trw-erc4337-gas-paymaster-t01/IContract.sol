// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error CapExceeded();
    error InsufficientDeposit();
    error InvalidSigner();
    error ExpiredAuthorization();
    error Paused();
    error NotOperator();
    error TransferFailed();

    event Deposited(address indexed sponsor, uint256 requested, uint256 credited);
    event Sponsored(address indexed account, address indexed relayer, uint256 charge);
    event Withdrawn(address indexed sponsor, uint256 amount);
    event PauseSet(bool paused);

    function token() external view returns (address);
    function operator() external view returns (address);
    function perAccountCap() external view returns (uint256);
    function depositOf(address sponsor) external view returns (uint256);
    function spentTotal() external view returns (uint256);
    function isPaused() external view returns (bool);

    function deposit(uint256 amount) external;
    function payFor(address account, uint256 charge, uint256 validUntil, uint8 v, bytes32 r, bytes32 s) external;
    function withdraw(uint256 amount) external;
    function setPaused(bool flag) external;
}
