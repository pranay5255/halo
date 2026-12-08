// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IHookERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IHookReceiver {
    function onTokenTransfer(address from, address to, uint256 amount) external;
}

interface IContract is IHookReceiver {
    error ZeroAmount();
    error InsufficientBalance();
    error TransferFailed();
    error NotToken();

    event Supplied(address indexed account, uint256 gross, uint256 fee, uint256 net);
    event Withdrawn(address indexed account, uint256 gross, uint256 fee, uint256 net);
    event TierChanged(address indexed account, uint8 newTier);

    function token() external view returns (IHookERC20);
    function supply(uint256 amount) external;
    function withdraw(uint256 amount) external;
    function balanceOf(address account) external view returns (uint256);
    function totalSupplied() external view returns (uint256);
    function feesAccrued() external view returns (uint256);
    function lifetimeVolume(address account) external view returns (uint256);
    function tierOf(address account) external view returns (uint8);
    function feeBpsFor(address account) external view returns (uint256);
}
