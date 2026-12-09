// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface ICurveToken {
    function mint(address to, uint256 amount) external;
    function burn(address from, uint256 amount) external;
}

interface IContract {
    error ZeroAddress();
    error InvalidConfiguration();
    error ZeroAmount();
    error InsufficientPayment();
    error CapExceeded();
    error InsufficientSupply();
    error AlreadyGraduated();
    error NothingToRefund();
    error TransferFailed();

    event Purchased(
        address indexed buyer,
        uint256 amount,
        uint256 cost,
        uint256 newReserve,
        uint256 newSupply
    );
    event Sold(
        address indexed seller,
        uint256 amount,
        uint256 proceeds,
        uint256 newReserve,
        uint256 newSupply
    );
    event RefundClaimed(address indexed buyer, uint256 amount);
    event Graduated(address indexed pool, uint256 amount, uint256 totalSupply);

    function buy(uint256 amount) external payable;
    function sell(uint256 amount) external;
    function claimRefund() external;
    function quote(uint256 amount) external view returns (uint256);
    function sellQuote(uint256 amount) external view returns (uint256);
    function reserve() external view returns (uint256);
    function sold() external view returns (uint256);
    function graduated() external view returns (bool);
    function contributionOf(address account) external view returns (uint256);
    function refundOf(address account) external view returns (uint256);
}
