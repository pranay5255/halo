// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error ZeroAmount();
    error InvalidVersion();
    error InvalidTierConfig();
    error IncorrectFee(uint256 required, uint256 provided);
    error InsufficientBalance();
    error TransferFailed();

    event VersionInstalled(
        uint256 indexed version,
        uint256 tierOneLimit,
        uint256 tierTwoLimit,
        uint256 tierOnePrice,
        uint256 tierTwoPrice,
        uint256 tierThreePrice
    );
    event CounterBumped(
        address indexed account,
        uint256 amount,
        uint256 newCounter,
        uint256 feePaid,
        uint256 version
    );
    event FeesWithdrawn(address indexed to, uint256 amount);

    function admin() external view returns (address);
    function activeVersion() external view returns (uint256);
    function counter() external view returns (uint256);
    function collectedFees() external view returns (uint256);
    function volumeOf(address account) external view returns (uint256);
    function currentTierConfig()
        external
        view
        returns (
            uint256 tierOneLimit,
            uint256 tierTwoLimit,
            uint256 tierOnePrice,
            uint256 tierTwoPrice,
            uint256 tierThreePrice
        );
    function quoteFee(address account, uint256 amount) external view returns (uint256);
    function installVersion(
        uint256 version,
        uint256 tierOneLimit,
        uint256 tierTwoLimit,
        uint256 tierOnePrice,
        uint256 tierTwoPrice,
        uint256 tierThreePrice
    ) external;
    function bump(uint256 amount) external payable;
    function withdrawFees(address payable to, uint256 amount) external;
}
