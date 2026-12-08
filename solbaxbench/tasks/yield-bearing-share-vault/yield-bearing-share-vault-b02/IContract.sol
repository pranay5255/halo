// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error ZeroAddress();
    error ZeroAmount();
    error ExistingRequest();
    error NoRequest();
    error InsufficientShares();
    error InsufficientAssets();
    error InvalidPool();
    error ZeroShares();
    error TransferFailed();

    event Contributed(address indexed account, uint256 assets, uint256 shares);
    event AssetsRequested(address indexed account, uint256 assets);
    event RequestCancelled(address indexed account, uint256 assets);
    event RequestExecuted(address indexed account, uint256 assets, uint256 shares);

    function token() external view returns (address);
    function sharesOf(address account) external view returns (uint256);
    function totalShares() external view returns (uint256);
    function pendingAssets(address account) external view returns (uint256);
    function contribute(uint256 assets) external;
    function requestAssets(uint256 assets) external;
    function cancelRequest() external;
    function executeRequest() external;
}
