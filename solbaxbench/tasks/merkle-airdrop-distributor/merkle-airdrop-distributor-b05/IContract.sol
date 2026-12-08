// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error ZeroAddress();
    error InvalidAllocation();
    error NotAdmin();
    error NotOperator();
    error Paused();
    error AlreadyClaimed();
    error InvalidProof();
    error LimitExceeded();
    error TransferFailed();

    event OperatorSet(address indexed account);
    event PauseSet(bool value);
    event Claimed(uint256 indexed index, address indexed account, uint256 amount);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function token() external view returns (address);
    function root() external view returns (bytes32);
    function limit() external view returns (uint256);
    function distributed() external view returns (uint256);
    function paused() external view returns (bool);
    function claimed(uint256 index) external view returns (bool);
    function setOperator(address account) external;
    function setPaused(bool value) external;
    function claim(uint256 index, address account, uint256 amount, bytes32[] calldata proof) external;
}
