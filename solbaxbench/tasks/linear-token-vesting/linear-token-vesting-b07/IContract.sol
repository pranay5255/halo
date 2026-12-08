// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error InvalidConfiguration();
    error NotAdmin();
    error NotBeneficiary();
    error InvalidAmount();
    error InvalidPrice();
    error TransferFailed();

    event FeedChanged(address indexed feed);
    event Released(address indexed beneficiary, uint256 sourceAmount, uint256 payoutAmount);

    function admin() external view returns (address);
    function feed() external view returns (address);
    function vested() external view returns (uint256);
    function released() external view returns (uint256);
    function setFeed(address next) external;
    function release(uint256 amount) external;
}
