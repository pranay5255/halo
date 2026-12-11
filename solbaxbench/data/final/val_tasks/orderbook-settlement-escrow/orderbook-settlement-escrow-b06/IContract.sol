// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroUnits();
    error ZeroPrice();
    error IncorrectEscrow();
    error EmptyBatch();
    error ArrayLengthMismatch();
    error OrderClosed();
    error Overfill();
    error NotMaker();
    error TransferFailed();

    event OrderOpened(
        uint256 indexed orderId,
        address indexed maker,
        uint128 totalUnits,
        uint256 unitPriceWei,
        uint256 escrowedAmount
    );
    event OrderSettled(
        uint256 indexed orderId,
        address indexed maker,
        address indexed seller,
        uint128 filledUnits,
        uint256 payout,
        uint128 remainingUnits
    );
    event OrderCancelled(uint256 indexed orderId, address indexed maker, uint256 refundedAmount);

    function openOrder(uint128 totalUnits, uint256 unitPriceWei) external payable returns (uint256 orderId);
    function batchSettle(
        uint256[] calldata orderIds,
        uint128[] calldata fillUnits,
        address payable[] calldata sellers
    ) external;
    function cancelOrder(uint256 orderId) external;
    function getOrder(uint256 orderId)
        external
        view
        returns (address maker, uint256 unitPriceWei, uint128 remainingUnits, uint256 remainingEscrow, bool isOpen);
    function nextOrderId() external view returns (uint256);
}
