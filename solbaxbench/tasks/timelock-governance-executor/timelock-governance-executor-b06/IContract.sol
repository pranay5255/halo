// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error Unauthorized();
    error ZeroEntries();
    error LengthMismatch();
    error IncorrectFunding();
    error UnknownOperation(uint256 id);
    error NotReady(uint256 id);
    error AlreadyExecuted(uint256 id);
    error CancelledOperation(uint256 id);
    error CallFailed(uint256 id);
    error NoClaimableReward();
    error RewardTransferFailed();

    event OperationScheduled(uint256 indexed id, address indexed target, address indexed proposer, uint64 readyAt, bytes data);
    event OperationExecuted(uint256 indexed id, address indexed target, address indexed caller);
    event OperationCancelled(uint256 indexed id);
    event RewardDeferred(address indexed account, uint256 amount);
    event RewardClaimed(address indexed account, uint256 amount);

    function scheduleBatch(address[] calldata targets, bytes[] calldata payloads) external payable returns (uint256 firstId, uint256 count);
    function executeBatch(uint256[] calldata ids) external;
    function cancelBatch(uint256[] calldata ids) external;
    function claimReward() external;

    function administrator() external view returns (address);
    function delaySeconds() external view returns (uint256);
    function rewardPerOperation() external view returns (uint256);
    function nextOperationId() external view returns (uint256);
    function claimableReward(address account) external view returns (uint256);
    function getOperation(uint256 id) external view returns (
        address target,
        uint64 readyAt,
        bool executed,
        bool cancelled,
        address proposer,
        bytes memory data
    );
}
