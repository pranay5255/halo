// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract HollowpineVoteLock is IContract {
    struct Lock {
        uint128 amount;
        uint64 start;
        uint64 end;
    }

    struct Point {
        uint64 blockNumber;
        uint96 weight;
    }

    uint256 private constant BPS = 10000;

    mapping(address => Lock) private locks;
    mapping(address => mapping(uint32 => Point)) private points;
    mapping(address => uint32) private counts;
    mapping(address => address) private delegateMap;
    mapping(address => uint256) private delegated;
    uint256 private totalWeight_;
    uint256 private fees_;
    uint64 private periodLength;
    uint64 private maxPeriods;
    address private admin;

    constructor(address admin_, uint64 periodLength_, uint64 maxPeriods_) {
        admin = admin_;
        periodLength = periodLength_;
        maxPeriods = maxPeriods_;
    }

    function feeFor(uint256 amount) public view override returns (uint256) {
        uint256 rate;
        if (amount >= 10 ether) {
            rate = 12;
        } else if (amount >= 1 ether) {
            rate = 30;
        } else {
            rate = 60;
        }
        uint256 product = amount * rate;
        return product / BPS;
    }

    function lock(uint64 periods) external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (periods == 0 || periods > maxPeriods) revert BadPeriods();
        if (locks[msg.sender].amount != 0) revert AlreadyLocked();
        uint256 fee = feeFor(msg.value);
        uint256 net = msg.value - fee;
        uint64 start = uint64(block.timestamp);
        uint64 end = start + periods * periodLength;
        locks[msg.sender] = Lock(uint128(net), start, end);
        fees_ += fee;
        totalWeight_ += net;
        emit Locked(msg.sender, msg.value, fee, end);
    }

    function currentWeight(address voter) public view override returns (uint256) {
        Lock storage l = locks[voter];
        if (l.amount == 0 || block.timestamp >= l.end) {
            return 0;
        }
        uint256 remainingTime = l.end - block.timestamp;
        uint256 wholeTerm = l.end - l.start;
        uint256 scaled = uint256(l.amount) * remainingTime;
        return scaled / wholeTerm;
    }

    function checkpoint() external override {
        uint256 weight = currentWeight(msg.sender);
        if (weight > type(uint96).max) revert WeightTooLarge();
        uint96 stored = uint96(weight);
        uint32 index = counts[msg.sender];
        points[msg.sender][index] = Point(uint64(block.number), stored);
        counts[msg.sender] = index + 1;
        emit Checkpointed(msg.sender, uint64(block.number), stored);
    }

    function delegate(address representative) external override {
        uint256 weight = currentWeight(msg.sender);
        if (weight == 0) revert ZeroWeight();
        if (representative == address(0)) revert BadRepresentative();
        address previous = delegateMap[msg.sender];
        if (previous != address(0)) {
            delegated[previous] -= weight;
        }
        delegated[representative] += weight;
        delegateMap[msg.sender] = representative;
        emit Delegated(msg.sender, representative, weight);
    }

    function withdraw() external override {
        Lock storage l = locks[msg.sender];
        if (l.amount == 0) revert NothingToWithdraw();
        if (block.timestamp < l.end) revert StillLocked();
        uint256 amount = l.amount;
        delete locks[msg.sender];
        totalWeight_ -= amount;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }

    function sweepFees() external override {
        if (msg.sender != admin) revert NotAdmin();
        uint256 amount = fees_;
        if (amount == 0) revert NoFees();
        fees_ = 0;
        (bool ok, ) = admin.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit FeesSwept(admin, amount);
    }

    function getCheckpoint(address voter, uint32 index) external view override returns (uint64 blockNumber, uint96 weight) {
        Point storage p = points[voter][index];
        return (p.blockNumber, p.weight);
    }

    function checkpointsLength(address voter) external view override returns (uint32) {
        return counts[voter];
    }

    function delegateWeight(address representative) external view override returns (uint256) {
        return delegated[representative];
    }

    function delegateOf(address voter) external view override returns (address) {
        return delegateMap[voter];
    }

    function totalWeight() external view override returns (uint256) {
        return totalWeight_;
    }

    function lockOf(address voter) external view override returns (uint256 amount, uint64 start, uint64 end) {
        Lock storage l = locks[voter];
        return (uint256(l.amount), l.start, l.end);
    }

    function feesCollected() external view override returns (uint256) {
        return fees_;
    }
}
