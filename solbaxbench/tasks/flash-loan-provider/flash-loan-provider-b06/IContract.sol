// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface ITokenPriceFeed {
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

interface IFlashBatchBorrower {
    function onBatchFlashLoan(
        address initiator,
        address token,
        uint256[] calldata amounts,
        uint256[] calldata fees,
        bytes calldata data
    ) external returns (bytes32);
}

interface IContract {
    error ZeroEntries();
    error ZeroAmount();
    error InvalidReceiver();
    error InvalidPrice();
    error StalePrice();
    error TransferFailed();
    error InvalidCallback();
    error RepaymentShortfall();

    event FlashLoanEntry(address indexed receiver, uint256 indexed entry, uint256 amount, uint256 fee);
    event FlashBatchExecuted(address indexed initiator, address indexed receiver, uint256 totalAmount, uint256 totalFee);

    function liquidityToken() external view returns (address);
    function priceFeed() external view returns (address);
    function feeBps() external pure returns (uint256);
    function minFeeUsd() external pure returns (uint256);
    function maxPriceAge() external pure returns (uint256);
    function quoteBatch(uint256[] calldata amounts)
        external
        view
        returns (uint256[] memory fees, uint256 totalAmount, uint256 totalFee);
    function flashBatch(address receiver, uint256[] calldata amounts, bytes calldata data) external;
}
