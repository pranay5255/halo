// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IPriceOracle {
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
    error EmptyBatch();
    error LengthMismatch();
    error ZeroAddress();
    error InvalidPrice();
    error StalePrice();
    error InsufficientMargin();
    error ExcessiveRepayment();
    error PositionStillSafe();
    error InsufficientCollateralBalance();
    error TransferFailed();

    event CollateralPosted(address indexed account, uint256 amount);
    event DebtDrawn(address indexed account, uint256 amount);
    event DebtRepaid(address indexed account, uint256 amount);
    event CollateralPulled(address indexed account, uint256 amount);
    event PositionSettled(
        address indexed account,
        address indexed payer,
        address indexed collateralRecipient,
        uint256 repaidDebt,
        uint256 seizedCollateral
    );

    function collateralToken() external view returns (address);
    function debtToken() external view returns (address);
    function priceOracle() external view returns (address);
    function maxPriceAge() external view returns (uint256);
    function borrowLtvBps() external view returns (uint256);
    function liquidationLtvBps() external view returns (uint256);
    function liquidationBonusBps() external view returns (uint256);
    function collateralOf(address account) external view returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function postCollateral(uint256 amount) external;
    function drawDebt(uint256 amount) external;
    function repayDebt(uint256 amount) external;
    function pullCollateral(uint256 amount) external;
    function batchSettle(address[] calldata accounts, uint256[] calldata repayAmounts, address collateralRecipient) external;
}
