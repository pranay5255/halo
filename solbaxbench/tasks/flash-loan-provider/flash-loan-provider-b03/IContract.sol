// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface INotionalPriceFeed {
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

interface IFlashBorrower {
    function onFlashLoan(
        address initiator,
        address token,
        uint256 amount,
        uint256 fee,
        bytes calldata data
    ) external returns (bytes32);
}

interface IContract {
    error ZeroAmount();
    error InvalidPrice();
    error StalePrice();
    error TransferFailed();
    error BadCallback();
    error InsufficientRepayment();

    event FlashLoanExecuted(
        address indexed initiator,
        address indexed receiver,
        uint256 amount,
        uint256 fee,
        uint256 tierBps
    );

    function loanToken() external view returns (address);
    function priceFeed() external view returns (address);
    function maxPriceAge() external view returns (uint256);
    function availableLiquidity() external view returns (uint256);
    function collectedFees() external view returns (uint256);
    function currentTierBps(uint256 amount) external view returns (uint256);
    function flashFee(uint256 amount) external view returns (uint256);
    function flashLoan(address receiver, uint256 amount, bytes calldata data) external;
}
