// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    struct ListingView {
        address seller;
        uint256 tokenId;
        uint256 price;
        uint64 royaltyBps;
        address pendingBuyer;
        bool requested;
        bool settled;
    }

    error InvalidSeller();
    error InvalidCreator();
    error InvalidPrice();
    error InvalidRoyalty();
    error ListingSettled();
    error PurchaseAlreadyRequested();
    error NoPendingPurchase();
    error IncorrectPayment(uint256 expected, uint256 actual);
    error NoRoyalty();
    error TransferFailed();

    event PurchaseRequested(address indexed buyer, uint256 tokenId, uint256 price);
    event SaleSettled(
        address indexed buyer,
        address indexed seller,
        uint256 tokenId,
        uint256 sellerProceeds,
        uint256 royaltyTotal
    );
    event RoyaltyRecorded(address indexed creator, uint256 amount);
    event RoyaltyWithdrawn(address indexed creator, uint256 amount);

    function requestPurchase() external payable;
    function executeSale() external;
    function withdrawRoyalty() external;
    function royaltyOwed(address account) external view returns (uint256);
    function listing() external view returns (ListingView memory);
}
