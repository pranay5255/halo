// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error BadPeriods();
    error AlreadyLocked();
    error StillLocked();
    error NothingToWithdraw();
    error WeightTooLarge();
    error ZeroWeight();
    error BadRepresentative();
    error NotAdmin();
    error NoFees();
    error TransferFailed();

    event Locked(address indexed voter, uint256 amount, uint256 fee, uint256 end);
    event Checkpointed(address indexed voter, uint64 blockNumber, uint96 weight);
    event Delegated(address indexed voter, address indexed representative, uint256 weight);
    event Withdrawn(address indexed voter, uint256 amount);
    event FeesSwept(address indexed admin, uint256 amount);

    function lock(uint64 periods) external payable;
    function checkpoint() external;
    function delegate(address representative) external;
    function withdraw() external;
    function sweepFees() external;
    function currentWeight(address voter) external view returns (uint256);
    function getCheckpoint(address voter, uint32 index) external view returns (uint64 blockNumber, uint96 weight);
    function checkpointsLength(address voter) external view returns (uint32);
    function delegateWeight(address representative) external view returns (uint256);
    function delegateOf(address voter) external view returns (address);
    function totalWeight() external view returns (uint256);
    function feeFor(uint256 amount) external view returns (uint256);
    function lockOf(address voter) external view returns (uint256 amount, uint64 start, uint64 end);
    function feesCollected() external view returns (uint256);
}
