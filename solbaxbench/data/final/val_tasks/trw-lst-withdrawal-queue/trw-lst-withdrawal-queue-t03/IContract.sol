// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    struct RequestView {
        address recipient;
        uint64 epochId;
        uint256 receiptAmount;
        uint16 feeBps;
        uint256 grossAmount;
        uint256 feeAmount;
        uint256 netAmount;
        bool paid;
    }

    struct EpochView {
        uint256 start;
        uint256 end;
        uint256 cursor;
        uint256 rate;
        uint256 requestCount;
        bool settled;
    }

    error ZeroAmount();
    error InvalidRecipient();
    error InvalidOperator();
    error InsufficientReceipts();
    error InsufficientLiquidity();
    error OnlyOperator();
    error EpochNotCurrent();
    error EpochAlreadySettled();
    error EpochNotSettled();
    error NoRequests();
    error InvalidRate();
    error InvalidBatchSize();
    error RequestOutOfRange();
    error RequestAlreadyPaid();
    error RequestNotReady();
    error TransferFailed();

    event Staked(address indexed account, uint256 assets, uint256 receipts);
    event ReceiptsTransferred(address indexed from, address indexed to, uint256 amount);
    event ExitRequested(
        uint256 indexed requestId,
        uint64 indexed epochId,
        address indexed recipient,
        uint256 receiptAmount,
        uint16 feeBps
    );
    event EpochSettled(uint64 indexed epochId, uint256 rate, uint256 requestCount);
    event RequestPaid(
        uint256 indexed requestId,
        address indexed recipient,
        uint256 grossAmount,
        uint256 feeAmount,
        uint256 netAmount
    );
    event PayoutDeferred(uint256 indexed requestId, address indexed recipient, uint256 netAmount);
    event Slashed(address indexed recipient, uint256 amount);

    function stake() external payable;
    function transferReceipts(address recipient, uint256 amount) external;
    function requestExit(uint256 receiptAmount) external returns (uint256 requestId);
    function settleEpoch(uint64 epochId, uint256 rate, uint256 maxPayouts) external;
    function processEpoch(uint64 epochId, uint256 maxPayouts) external;
    function claim(uint256 requestId) external;
    function slash(uint256 amount) external;

    function receiptBalanceOf(address account) external view returns (uint256);
    function lifetimeStakeOf(address account) external view returns (uint256);
    function feeBpsFor(address account) external view returns (uint16);
    function currentEpochId() external view returns (uint64);
    function totalReceipts() external view returns (uint256);
    function totalQueuedReceipts() external view returns (uint256);
    function totalFees() external view returns (uint256);
    function totalSlashed() external view returns (uint256);
    function requestCount() external view returns (uint256);
    function operator() external view returns (address);
    function getRequest(uint256 requestId) external view returns (RequestView memory);
    function getEpoch(uint64 epochId) external view returns (EpochView memory);
}
