// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IERC721 {
    function transferFrom(address from, address to, uint256 id) external;
}

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error ZeroAddress();
    error AlreadyStaked();
    error NotStaker();
    error NoCredit();
    error BadPrice();
    error TransferFailed();
    event Staked(address indexed account, uint256 indexed id);
    event Credited(address indexed account, uint256 indexed id, uint256 amount);
    event Exited(address indexed account, uint256 indexed id);
    event Redeemed(address indexed account, uint256 quoteAmount, uint256 tokenAmount);
    function stake(uint256 id) external;
    function checkpoint(uint256 id) external;
    function exit(uint256 id) external;
    function exitBatch(uint256[] calldata ids) external;
    function redeem() external;
    function stakerOf(uint256 id) external view returns (address);
    function creditOf(address account) external view returns (uint256);
    function since(uint256 id) external view returns (uint256);
}
