// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function quote() external view returns (uint256);
}

interface IContract {
    error ZeroAddress();
    error NotAdmin();
    error ZeroAmount();
    error InvalidProof();
    error AlreadyClaimed();
    error TransferFailed();

    event FeedChanged(address indexed feed);
    event Converted(address indexed account, uint256 inputAmount, uint256 outputAmount);

    function admin() external view returns (address);
    function inputToken() external view returns (address);
    function outputToken() external view returns (address);
    function feed() external view returns (address);
    function root() external view returns (bytes32);
    function claimed(address account) external view returns (bool);
    function setFeed(address newFeed) external;
    function claim(uint256 inputAmount, bytes32[] calldata proof) external;
}
