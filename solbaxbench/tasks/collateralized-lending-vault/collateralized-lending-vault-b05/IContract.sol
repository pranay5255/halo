// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function latestPrice() external view returns (uint256);
}

interface IContract {
    error NotAdmin();
    error NotOperator();
    error ZeroAmount();
    error ZeroAddress();
    error InvalidFactor();
    error Paused();
    error UnderCollateralized();
    error InsufficientCollateral();
    error TransferFailed();
    error OracleZero();

    event CollateralDeposited(address indexed user, uint256 amount);
    event CollateralWithdrawn(address indexed user, uint256 amount);
    event Borrowed(address indexed user, uint256 amount);
    event Repaid(address indexed user, uint256 amount);
    event OperatorUpdated(address indexed account);
    event PriceFeedUpdated(address indexed feed);
    event CollateralFactorUpdated(uint256 factor);
    event PauseUpdated(bool paused);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function paused() external view returns (bool);
    function collateralFactorBps() external view returns (uint256);
    function priceFeed() external view returns (IPriceFeed);
    function collateralToken() external view returns (IERC20);
    function loanToken() external view returns (IERC20);
    function collateralOf(address user) external view returns (uint256);
    function debtOf(address user) external view returns (uint256);

    function setOperator(address account) external;
    function setPriceFeed(IPriceFeed feed) external;
    function setCollateralFactor(uint256 factorBps) external;
    function setPaused(bool pause) external;
    function depositCollateral(uint256 amount) external;
    function withdrawCollateral(uint256 amount) external;
    function borrow(uint256 amount) external;
    function repay(uint256 amount) external;
}
