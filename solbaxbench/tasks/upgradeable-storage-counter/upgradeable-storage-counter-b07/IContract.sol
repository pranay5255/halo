// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IConversionToken {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IConversionFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error InvalidConfiguration();
    error NotAdmin();
    error InvalidVersion();
    error ZeroAmount();
    error InvalidPrice();
    error ZeroOutput();
    error TransferFailed();

    event VersionSelected(uint256 version);
    event Converted(address indexed caller, uint256 version, uint256 inputAmount, uint256 outputAmount, uint256 count);

    function admin() external view returns (address);
    function inputToken() external view returns (address);
    function outputToken() external view returns (address);
    function feed() external view returns (address);
    function version() external view returns (uint256);
    function conversionCount() external view returns (uint256);
    function setVersion(uint256 next) external;
    function convert(uint256 amount) external returns (uint256 outputAmount);
}
