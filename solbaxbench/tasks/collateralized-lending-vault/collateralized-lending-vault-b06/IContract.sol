// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error LengthMismatch();
    error PositionNotFound();
    error NotPositionOwner();
    error ExceedsMaxBorrow();
    error RepayExceedsDebt();
    error TransferFailed();

    event PositionOpened(address indexed owner, uint256 indexed positionId, uint256 collateralAmount, uint256 debtAmount);
    event BatchRepaid(address indexed owner, uint256 totalRepaid, uint256 collateralReleased);

    function openPosition(uint256 collateralAmount, uint256 debtAmount) external returns (uint256 positionId);
    function batchRepay(uint256[] calldata positionIds, uint256[] calldata repayAmounts) external;
    function positionState(uint256 positionId) external view returns (address owner, uint256 collateralAmount, uint256 debtAmount);
    function maxBorrowable(uint256 collateralAmount) external view returns (uint256);
    function collateralToken() external view returns (address);
    function debtToken() external view returns (address);
    function nextPositionId() external view returns (uint256);
    function totalOpenDebt() external view returns (uint256);
    function maxLoanPerCollateralWad() external view returns (uint256);
}
