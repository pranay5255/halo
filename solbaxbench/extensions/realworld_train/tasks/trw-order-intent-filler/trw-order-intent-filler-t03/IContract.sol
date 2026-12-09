// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAddress();
    error ZeroAmount();
    error NotMaker();
    error OrderExpired();
    error InvalidSignature();
    error Overfill();
    error BondTooSmall();
    error InputTransferFailed();
    error InsufficientReserve();
    error OutputTransferFailed();
    error TransferFailed();

    event BondPosted(address indexed filler, uint256 amount);
    event BondReleased(address indexed filler, uint256 amount);
    event OutputDeposited(uint256 amount);
    event OrderFilled(bytes32 indexed digest, address indexed filler, uint256 inputReceived, uint256 outputPaid, uint256 fee);
    event SettlementFailed(bytes32 indexed digest, address indexed filler, uint256 slashedBond);

    function inputToken() external view returns (address);
    function outputToken() external view returns (address);
    function maker() external view returns (address);
    function tierStep() external view returns (uint256);
    function bondRequirement() external view returns (uint256);
    function bondOf(address filler) external view returns (uint256);
    function filledInput(bytes32 digest) external view returns (uint256);
    function orderDeadline(bytes32 digest) external view returns (uint64);
    function fillerVolume(address filler) external view returns (uint256);
    function totalFeesAccrued() external view returns (uint256);
    function feeTierBps(address filler) external view returns (uint256);
    function depositOutput(uint256 amount) external;
    function bond() external payable;
    function unbond() external;
    function fill(uint256 inputAmount, uint256 outputAmount, uint256 nonce, uint64 deadline, uint256 fillInput, uint8 v, bytes32 r, bytes32 s) external;
}
