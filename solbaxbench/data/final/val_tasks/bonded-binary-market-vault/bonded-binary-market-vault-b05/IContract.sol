// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error NotAdmin();
    error NotOperator();
    error ZeroAddress();
    error MarketNotConfigured();
    error AlreadyConfigured();
    error InvalidAsset();
    error InvalidCloseTime();
    error FeeTooLarge();
    error ZeroAmount();
    error InvalidOutcome();
    error MarketClosed();
    error TransferFailed();
    error AlreadyFinalized();
    error MarketNotClosed();
    error NoWinningShares();
    error NotFinalized();
    error NoPosition();

    event OperatorSet(address indexed operator);
    event MarketConfigured(address indexed asset, uint64 closeTime, uint16 feeBps);
    event Deposited(address indexed account, uint8 indexed outcome, uint256 amount, uint256 net, uint256 fee);
    event Finalized(uint8 indexed winningOutcome);
    event Redeemed(address indexed account, uint256 payout);
    event FeesClaimed(address indexed admin, uint256 amount);

    function setOperator(address newOperator) external;
    function configureMarket(IERC20 asset, uint64 closeTime, uint256 feeBpsRaw) external;
    function deposit(uint256 amount, uint8 outcome) external;
    function finalize(uint8 winningOutcome) external;
    function redeem() external;
    function claimFees() external;
    function admin() external view returns (address);
    function operator() external view returns (address);
    function configured() external view returns (bool);
    function asset() external view returns (IERC20);
    function closeTime() external view returns (uint64);
    function feeBps() external view returns (uint16);
    function finalized() external view returns (bool);
    function winningOutcome() external view returns (uint8);
    function sharesOf(uint8 outcome, address account) external view returns (uint256);
    function totalOutcome(uint8 outcome) external view returns (uint256);
    function pool() external view returns (uint256);
    function feesAccrued() external view returns (uint256);
}
