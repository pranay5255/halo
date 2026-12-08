// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidSetup();
    error Unauthorized();
    error IndexOutOfRange();
    error InvalidClaim();
    error AlreadyClaimed();
    error InvalidProof();
    error AllocationExceeded();
    error TransferFailed();

    event OperatorChanged(address indexed operator);
    event Distributed(uint256 indexed index, address indexed account, uint256 amount);

    function setOperator(address newOperator) external;
    function distribute(uint256 index, address account, uint256 amount, bytes32[] calldata proof) external;
    function admin() external view returns (address);
    function operator() external view returns (address);
    function token() external view returns (address);
    function root() external view returns (bytes32);
    function allocation() external view returns (uint256);
    function distributed() external view returns (uint256);
    function claimed(uint64 index) external view returns (bool);
}
