// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error NotOperator();
    error NotApprover();
    error TokenNotAllowed();
    error UnknownRequest();
    error AmountZero();
    error DeadlinePassed();
    error DeadlineTooLong();
    error DuplicateRequest();
    error Cancelled();
    error Expired();
    error BitSpent();
    error AlreadySettled();
    error InvalidSignature();
    error TransferFailed();

    event Requested(bytes32 indexed requestId, address indexed approver, uint256 amount);
    event Settled(bytes32 indexed requestId, address indexed approver, address indexed recipient, uint256 amount);
    event RequestCancelled(bytes32 indexed requestId, address indexed approver);
    event TokenAllowed(address indexed token);

    function operator() external view returns (address);
    function maxWindow() external view returns (uint64);
    function tokenAllowed(address token) external view returns (bool);
    function isBitSpent(address approver, uint256 bitIndex) external view returns (bool);
    function getRequest(bytes32 requestId)
        external
        view
        returns (
            address token,
            address approver,
            address recipient,
            uint256 amount,
            uint256 bitIndex,
            uint64 deadline,
            uint256 filledAmount,
            bool cancelled
        );
    function request(
        address token,
        address approver,
        address recipient,
        uint256 amount,
        uint256 bitIndex,
        uint64 deadline
    )
    external
    returns (bytes32 requestId);
    function execute(bytes32 requestId, uint8 v, bytes32 r, bytes32 s) external;
    function cancel(bytes32 requestId) external;
    function allowToken(address token) external;
}
