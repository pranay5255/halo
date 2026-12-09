// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IFlashMintReceiver {
    function onFlashMint(uint256 amount, uint256 fee) external;
}

interface IContract {
    error ZeroAmount();
    error NotOwner();
    error Paused();
    error FeeTooHigh();
    error RequestPending();
    error NoRequest();
    error TooEarly(uint64 executableAt);
    error FlashBusy();
    error TransferFailed();
    error InsufficientRepayment(uint256 shortfall);

    event FlashRequested(address indexed account, uint256 amount, uint64 executableAt);
    event RequestCancelled(address indexed account);
    event FlashSettled(address indexed account, uint256 amount, uint256 fee);
    event FeesSwept(address indexed treasury, uint256 amount);
    event PauseChanged(bool paused);

    function requestFlash(uint256 amount) external;
    function cancelRequest() external;
    function executeFlash() external;
    function sweepFees() external;
    function setPaused(bool value) external;
    function pendingRequest(address account) external view returns (uint256 amount, uint64 executableAt);
    function flashFee(uint256 amount) external view returns (uint256);
    function feeBalance() external view returns (uint256);
}
