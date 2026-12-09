// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAddress();
    error InvalidCurve();
    error ZeroAmount();
    error CurveClosed();
    error SupplyCapExceeded();
    error GraduationNotReached();
    error InsufficientPayment();
    error TotalAboveLimit();
    error PayoutBelowLimit();
    error InsufficientTokens();
    error InsufficientReserve();
    error ZeroPayout();
    error NoRefund();
    error NoFees();
    error Unauthorized();
    error TransferFailed();

    event Bought(
        address indexed buyer,
        uint256 amount,
        uint256 curveCost,
        uint256 fee,
        uint256 referralReward,
        uint256 overpayment
    );
    event ReferralPaid(address indexed referrer, uint256 amount);
    event Sold(
        address indexed seller,
        uint256 amount,
        uint256 curveValue,
        uint256 fee,
        uint256 payout
    );
    event RefundCredited(address indexed buyer, uint256 amount);
    event RefundClaimed(address indexed buyer, uint256 amount);
    event Graduated(address indexed pool, uint256 supply, uint256 swept);
    event FeesWithdrawn(address indexed recipient, uint256 amount);

    function buy(uint256 amount, uint256 maxTotal, address referrer) external payable returns (uint256 total);
    function sell(uint256 amount, uint256 minPayout) external returns (uint256 payout);
    function claimRefund() external returns (uint256 amount);
    function graduate() external returns (uint256 swept);
    function withdrawFees() external returns (uint256 amount);

    function quoteBuy(uint256 amount)
        external
        view
        returns (uint256 curveCost, uint256 fee, uint256 total);
    function quoteSell(uint256 amount)
        external
        view
        returns (uint256 curveValue, uint256 fee, uint256 payout);
    function balanceOf(address account) external view returns (uint256);
    function refundOf(address account) external view returns (uint256);
    function reserve() external view returns (uint256);
    function supply() external view returns (uint256);
    function volume() external view returns (uint256);
    function totalRefunds() external view returns (uint256);
    function feeBalance() external view returns (uint256);
    function graduated() external view returns (bool);
    function pool() external view returns (address);
    function feeRecipient() external view returns (address);
    function graduationSupply() external view returns (uint64);
    function basePrice() external view returns (uint256);
    function slope() external view returns (uint256);
    function currentFeeBps() external view returns (uint256);
    function spotPrice() external view returns (uint256);
}
