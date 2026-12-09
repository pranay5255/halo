// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
}

interface IContract {
    error OrderExpired();
    error ZeroFill();
    error InvalidSignature();
    error FillExceedsOrder();
    error FillerCapExceeded();
    error TransferFailed();
    error NothingReceived();
    error InsufficientInventory();

    event Filled(address indexed filler, uint256 inputAmount, uint256 payout);

    function maker() external view returns (address);
    function inputToken() external view returns (address);
    function outputToken() external view returns (address);
    function inputTotal() external view returns (uint256);
    function outputTotal() external view returns (uint256);
    function deadline() external view returns (uint64);
    function fillerCap() external view returns (uint256);
    function filledAmount() external view returns (uint256);
    function contributed(address filler) external view returns (uint256);
    function orderDigest() external view returns (bytes32);
    function fill(uint256 fillAmount, uint8 v, bytes32 r, bytes32 s) external;
}
