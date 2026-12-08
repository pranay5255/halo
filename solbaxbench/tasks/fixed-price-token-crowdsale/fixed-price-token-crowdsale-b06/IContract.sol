// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAddress();
    error ZeroPrice();
    error LengthMismatch();
    error ZeroAmount();
    error IncorrectPayment(uint256 expected, uint256 actual);
    error SaleCapExceeded();
    error AmountTooLarge();
    error TokenTransferFailed();
    error Unauthorized();
    error EthTransferFailed();

    event Purchase(address indexed buyer, address indexed recipient, uint256 tokenAmount, uint256 cost);
    event ProceedsWithdrawn(address indexed treasury, uint256 amount);

    function buyBatch(address[] calldata recipients, uint256[] calldata tokenAmounts) external payable;
    function withdrawProceeds() external;
    function quoteBatch(uint256[] calldata tokenAmounts) external view returns (uint256);
    function token() external view returns (IERC20);
    function treasury() external view returns (address);
    function pricePerToken() external view returns (uint256);
    function saleCap() external view returns (uint64);
    function soldTokens() external view returns (uint64);
    function remainingTokens() external view returns (uint64);
}
