// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IPerpPriceFeed {
    function latestRoundData()
        external
        view
        returns (
            uint80 roundId,
            int256 answer,
            uint256 startedAt,
            uint256 updatedAt,
            uint80 answeredInRound
        );
}

interface IContract {
    error ZeroAmount();
    error ZeroAddress();
    error InvalidCloseFactor();
    error TransferFailed();
    error PositionAlreadyOpen();
    error NoPosition();
    error InvalidPrice();
    error StalePrice();
    error FundingRange();
    error InsufficientCollateral();
    error PositionHealthy();
    error CloseFactorExceeded();
    error UnknownRequest();
    error NotRequester();
    error RequestExpired();
    error PositionChanged();

    event FundingAdvanced(int256 fundingIndex, uint256 elapsed);
    event FundingApplied(address indexed trader, uint256 charged, int256 fundingIndex);
    event PositionOpened(address indexed trader, uint256 collateralAmount, uint256 size, int256 entryFundingIndex);
    event CollateralDeposited(address indexed trader, uint256 amount, uint256 collateralAfter);
    event CollateralWithdrawn(address indexed trader, uint256 amount, uint256 collateralAfter);
    event LiquidationRequested(
        uint256 indexed requestId,
        address indexed liquidator,
        address indexed trader,
        uint256 closeSize,
        uint256 quotedPrice,
        uint256 collateralAfterFunding,
        int256 fundingIndex
    );
    event LiquidationExecuted(
        uint256 indexed requestId,
        address indexed liquidator,
        address indexed trader,
        uint256 closeSize,
        uint256 collateralSeized,
        uint256 remainingSize,
        uint256 remainingCollateral
    );

    function collateralToken() external view returns (address);
    function priceFeed() external view returns (address);
    function maxPriceAge() external view returns (uint256);
    function requestLifetime() external view returns (uint256);
    function initialMarginBps() external view returns (uint256);
    function maintenanceMarginBps() external view returns (uint256);
    function fundingRatePerSecond() external view returns (uint256);
    function closeFactorBps() external view returns (uint64);
    function fundingIndex() external view returns (int256);
    function lastFundingUpdate() external view returns (uint64);
    function openInterest() external view returns (uint256);
    function positionOf(address account)
        external
        view
        returns (uint256 collateral, uint256 size, int256 entryFundingIndex);
    function liquidationRequest(uint256 requestId)
        external
        view
        returns (
            address trader,
            address liquidator,
            uint256 closeSize,
            uint256 positionSize,
            uint256 quotedPrice,
            uint256 collateralAtRequest,
            int256 fundingIndexAtRequest,
            uint64 createdAt,
            bool active
        );
    function syncFunding() external;
    function openPosition(uint256 collateralAmount, uint256 size) external;
    function depositCollateral(uint256 amount) external;
    function withdrawCollateral(uint256 amount) external;
    function requestLiquidation(address trader, uint256 closeSize) external returns (uint256 requestId);
    function executeLiquidation(uint256 requestId) external;
}
