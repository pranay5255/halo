// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IHookReceiver {
    function tokensReceived(
        address operator,
        address from,
        address to,
        uint256 amount,
        bytes calldata data,
        bytes calldata operatorData
    ) external;
}

interface IHookToken is IERC20 {}

interface IContract {
    error ZeroAmount();
    error InsufficientBalance();
    error TransferFailed();
    error NotAdmin();
    error NotOperator();
    error NotToken();
    error PoolPaused();
    error InvalidAddress();

    event Supplied(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);
    event OperatorSet(address indexed previousOperator, address indexed newOperator);
    event PauseSet(bool paused);

    function supply(uint256 amount) external;
    function withdraw(uint256 amount) external;
    function balanceOf(address account) external view returns (uint256);
    function totalDeposited() external view returns (uint256);
    function setOperator(address newOperator) external;
    function setPaused(bool pause) external;
    function admin() external view returns (address);
    function operator() external view returns (address);
    function token() external view returns (address);
    function paused() external view returns (bool);
    function tokensReceived(
        address operator,
        address from,
        address to,
        uint256 amount,
        bytes calldata data,
        bytes calldata operatorData
    ) external;
}
