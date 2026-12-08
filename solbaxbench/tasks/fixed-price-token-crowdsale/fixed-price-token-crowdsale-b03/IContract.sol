// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error ZeroPayment();
    error ZeroRate();
    error ZeroAddress();
    error SaleCapExceeded();
    error InventoryShortfall();
    error TokenTransferFailed();
    error InvalidTier();
    error NotTreasury();
    error NoProceeds();
    error ProceedsTransferFailed();

    event Purchased(
        address indexed buyer,
        uint256 paymentWei,
        uint256 grossTokens,
        uint256 feeTokens,
        uint256 netTokens,
        uint256 buyerCumulativeGross,
        uint256 totalSold,
        uint256 feeBps,
        uint8 tier
    );

    event ProceedsWithdrawn(address indexed treasury, uint256 amount);

    function buy() external payable;
    function withdrawProceeds() external;
    function quote(uint256 paymentWei, address buyer) external view returns (uint256 grossTokens, uint256 feeTokens, uint256 netTokens, uint256 feeBps, uint8 tier);
    function currentTier(address buyer) external view returns (uint8);
    function feeBpsForTier(uint8 tier) external pure returns (uint256);
    function token() external view returns (IERC20);
    function treasury() external view returns (address);
    function tokensPerWei() external view returns (uint256);
    function saleCap() external view returns (uint256);
    function sold() external view returns (uint256);
    function purchasedBy(address buyer) external view returns (uint256);
    function remainingCap() external view returns (uint256);
}
