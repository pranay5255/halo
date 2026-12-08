// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    struct Order {
        address payable recipient;
        uint256 price;
    }

    error ZeroOrders();
    error ZeroPrice();
    error UnderfundedBatch(uint256 required, uint256 provided);
    error TransferFailed();
    error FeeTransferFailed();

    event OrderFilled(uint256 indexed index, address indexed recipient, uint256 price);
    event FeeCollected(address indexed payer, uint256 requested, uint256 collected);
    event BatchFilled(address indexed payer, uint256 orderCount, uint256 totalValue, uint256 feeCollected, uint8 tier);

    function feeToken() external view returns (address);
    function feeCollectedTotal() external view returns (uint256);
    function tierBps(uint256 totalValue) external view returns (uint8 tier, uint256 bps);
    function executeBatch(Order[] calldata orders) external payable;
}
