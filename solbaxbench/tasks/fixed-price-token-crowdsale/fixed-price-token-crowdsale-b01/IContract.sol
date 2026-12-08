// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error NotAdmin();
    error ZeroAmount();
    error ZeroAddress();
    error InvalidPrice();
    error AccountCapExceeded();
    error SaleCapExceeded();
    error InsufficientProceeds();
    error TransferFailed();

    event Contributed(address indexed buyer, uint256 amountPaid, uint256 tokensBought, uint256 newContribution);
    event PerAccountCapUpdated(uint256 newCap);
    event ProceedsWithdrawn(address indexed to, uint256 amount);

    function admin() external view returns (address);
    function saleToken() external view returns (address);
    function pricePerToken() external view returns (uint256);
    function perAccountCap() external view returns (uint256);
    function saleCap() external view returns (uint256);
    function totalRaised() external view returns (uint256);
    function contributions(address account) external view returns (uint256);
    function setPerAccountCap(uint256 newCap) external;
    function contribute() external payable;
    function withdrawProceeds(address payable to, uint256 amount) external;
}
