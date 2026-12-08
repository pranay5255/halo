// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error ZeroAddress();
    error UnitsTooLow();
    error TransferFailed();

    event Wrapped(address indexed caller, address indexed recipient, uint256 requestedAmount, uint256 mintedUnits);
    event Unwrapped(address indexed caller, address indexed recipient, uint256 burnedUnits, uint256 assetAmount);

    function asset() external view returns (address);
    function totalUnits() external view returns (uint256);
    function unitBalance(address account) external view returns (uint256);
    function wrapFor(address recipient, uint256 amount) external;
    function unwrapTo(address recipient, uint256 units) external;
}
