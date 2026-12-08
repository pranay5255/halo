// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract ClockworkRoundRewards is IContract {
    address private immutable registrar = msg.sender;
    struct Position {
        address member;
        uint8 rate;
        bool live;
        uint32 openedAt;
        uint32 earnedAt;
    }
    mapping(uint8 => Position) private records;
    uint32 public override epoch;

    function ownerOf(uint8 collectible) external view override returns (address) {
        return records[collectible].member;
    }

    function active(uint8 collectible) external view override returns (bool) {
        return records[collectible].live;
    }

    function unlockEpoch(uint8 collectible) external view override returns (uint256) {
        Position storage position = records[collectible];
        return position.live ? uint256(position.openedAt) + 4 : 0;
    }

    function pending(uint8 collectible) external view override returns (uint256) {
        if (records[collectible].earnedAt > records[collectible].openedAt) return 0;
        return _pending(collectible);
    }

    function register(uint8 collectible, address member, uint8 rate) external override {
        if (msg.sender != registrar) revert RegistrarRequired();
        if (collectible >= 8 || member == address(0) || rate == 0 || rate > 5 || records[collectible].member != address(0)) {
            revert InvalidPosition();
        }
        records[collectible].member = member;
        records[collectible].rate = rate;
    }

    function advance(uint32 next) external override {
        if (msg.sender != registrar) revert RegistrarRequired();
        if (next < epoch) revert InvalidPosition();
        epoch = next;
    }

    function stake(uint8 collectible) external override {
        Position storage position = records[collectible];
        if (position.member != msg.sender) revert OwnerRequired();
        if (position.live) revert InvalidPosition();
        position.live = true;
        position.openedAt = epoch;
        position.earnedAt = epoch;
        emit Staked(collectible);
    }

    function claim(uint8 collectible) external override returns (uint256 amount) {
        Position storage position = records[collectible];
        if (position.member != msg.sender) revert OwnerRequired();
        if (!position.live) revert InvalidPosition();
        amount = _pending(collectible);
        if (amount != 0) {
            position.earnedAt = epoch;
            emit RewardClaimed(collectible, amount);
        }
    }

    function unstake(uint8 collectible) external override returns (uint256 amount) {
        Position storage position = records[collectible];
        if (position.member != msg.sender) revert OwnerRequired();
        if (!position.live || uint256(epoch) < uint256(position.openedAt) + 4) revert InvalidPosition();
        amount = _pending(collectible);
        position.live = false;
        emit Unstaked(collectible, amount);
    }

    function _pending(uint8 collectible) private view returns (uint256) {
        Position storage position = records[collectible];
        return position.live ? uint256(epoch - position.earnedAt) * position.rate : 0;
    }
}
