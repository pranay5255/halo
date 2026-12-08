// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC721} from "./IContract.sol";

contract PetalStakeHarbor is IContract {
    IERC721 private immutable _nft;
    address private immutable _manager;

    uint256 private constant SCALE = 1e18;
    uint256 private _totalStaked;
    uint256 private _accRewardPerStake;
    uint256 private _managerFees;

    mapping(address => uint256) private _stakedCount;
    mapping(address => uint256) private _rewardDebt;
    mapping(address => uint256) private _grossStored;
    mapping(address => uint256) private _deferredNet;
    mapping(uint256 => address) private _staker;

    constructor(IERC721 nft_, address manager_) {
        _nft = nft_;
        _manager = manager_;
    }

    function nft() external view override returns (IERC721) {
        return _nft;
    }

    function manager() external view override returns (address) {
        return _manager;
    }

    function stake(uint256 tokenId) external override {
        if (_staker[tokenId] != address(0)) revert AlreadyStaked();
        _settle(msg.sender);
        _nft.transferFrom(msg.sender, address(this), tokenId);
        _staker[tokenId] = msg.sender;
        _stakedCount[msg.sender] += 1;
        _totalStaked += 1;
        _rewardDebt[msg.sender] = _stakedCount[msg.sender] * _accRewardPerStake;
        emit Staked(msg.sender, tokenId);
    }

    function stakeBatch(uint256[] calldata tokenIds) external override {
        uint256 length = tokenIds.length;
        if (length == 0) revert LengthZero();
        _settle(msg.sender);
        for (uint256 i = 0; i < length; i++) {
            uint256 tokenId = tokenIds[i];
            if (_staker[tokenId] != address(0)) revert AlreadyStaked();
            _nft.transferFrom(msg.sender, address(this), tokenId);
            _staker[tokenId] = msg.sender;
            emit Staked(msg.sender, tokenId);
        }
        _stakedCount[msg.sender] += length;
        _totalStaked += length;
        _rewardDebt[msg.sender] = _stakedCount[msg.sender] * _accRewardPerStake;
    }

    function fundRewards() external payable override {
        if (msg.sender != _manager) revert NotManager();
        if (msg.value == 0) revert ZeroValue();
        if (_totalStaked == 0) revert NoActiveStake();
        _accRewardPerStake += (msg.value * SCALE) / _totalStaked;
        emit RewardsFunded(msg.sender, msg.value);
    }

    function claim(address payable recipient) external override {
        if (recipient == address(0)) revert ZeroAddress();
        _settle(msg.sender);
        _payout(msg.sender, recipient, _stakedCount[msg.sender]);
    }

    function exitAndCollect(uint256[] calldata tokenIds, address payable recipient) external override {
        uint256 length = tokenIds.length;
        if (length == 0) revert LengthZero();
        if (recipient == address(0)) revert ZeroAddress();

        _settle(msg.sender);
        uint256 tierCount = _stakedCount[msg.sender];

        for (uint256 i = 0; i < length; i++) {
            uint256 tokenId = tokenIds[i];
            if (_staker[tokenId] != msg.sender) revert NotTokenOwner();
            _staker[tokenId] = address(0);
            _nft.transferFrom(address(this), msg.sender, tokenId);
            emit Unstaked(msg.sender, tokenId);
        }

        _stakedCount[msg.sender] -= length;
        _totalStaked -= length;
        _rewardDebt[msg.sender] = _stakedCount[msg.sender] * _accRewardPerStake;

        _payout(msg.sender, recipient, tierCount);
    }

    function withdrawDeferred(address payable recipient) external override {
        if (recipient == address(0)) revert ZeroAddress();
        uint256 amount = _deferredNet[msg.sender];
        if (amount == 0) revert ZeroValue();
        _deferredNet[msg.sender] = 0;
        (bool ok, ) = recipient.call{value: amount}("");
        if (!ok) {
            _deferredNet[msg.sender] = amount;
            revert TransferFailed();
        }
        emit Claimed(msg.sender, recipient, 0, 0, amount);
    }

    function collectFees(address payable recipient) external override {
        if (msg.sender != _manager) revert NotManager();
        if (recipient == address(0)) revert ZeroAddress();
        uint256 amount = _managerFees;
        if (amount == 0) revert ZeroValue();
        _managerFees = 0;
        (bool ok, ) = recipient.call{value: amount}("");
        if (!ok) {
            _managerFees = amount;
            revert TransferFailed();
        }
        emit FeesCollected(recipient, amount);
    }

    function previewClaim(address account) external view override returns (uint256 grossReward, uint256 feeAmount, uint256 netPayout, uint256 deferredAmount) {
        grossReward = _grossStored[account] + _earned(account);
        feeAmount = _feeFor(grossReward, _stakedCount[account]);
        deferredAmount = _deferredNet[account];
        netPayout = grossReward - feeAmount + deferredAmount;
    }

    function stakedBalanceOf(address account) external view override returns (uint256) {
        return _stakedCount[account];
    }

    function stakerOf(uint256 tokenId) external view override returns (address) {
        return _staker[tokenId];
    }

    function pendingManagerFees() external view override returns (uint256) {
        return _managerFees;
    }

    function _settle(address account) private {
        uint256 newlyEarned = _earned(account);
        if (newlyEarned != 0) {
            _grossStored[account] += newlyEarned;
        }
        _rewardDebt[account] = _stakedCount[account] * _accRewardPerStake;
    }

    function _earned(address account) private view returns (uint256) {
        uint256 count = _stakedCount[account];
        if (count == 0) {
            return 0;
        }
        uint256 accumulated = count * _accRewardPerStake;
        uint256 debt = _rewardDebt[account];
        if (accumulated <= debt) {
            return 0;
        }
        return (accumulated - debt) / SCALE;
    }

    function _feeFor(uint256 grossReward, uint256 count) private pure returns (uint256) {
        if (grossReward == 0 || count == 0) {
            return 0;
        }
        uint256 bps;
        if (count == 1) {
            bps = 800;
        } else if (count <= 3) {
            bps = 500;
        } else {
            bps = 200;
        }
        return (grossReward * bps) / 10_000;
    }

    function _payout(address account, address payable recipient, uint256 tierCount) private {
        uint256 grossReward = _grossStored[account];
        uint256 deferredAmount = _deferredNet[account];
        uint256 feeAmount = _feeFor(grossReward, tierCount);
        uint256 payoutAmount = grossReward - feeAmount + deferredAmount;

        _grossStored[account] = 0;
        _deferredNet[account] = 0;
        _managerFees += feeAmount;

        if (payoutAmount == 0) {
            emit Claimed(account, recipient, grossReward, feeAmount, 0);
            return;
        }

        (bool ok, ) = recipient.call{value: payoutAmount}("");
        if (!ok) {
            _grossStored[account] = grossReward;
            _deferredNet[account] = deferredAmount;
            _managerFees -= feeAmount;
            revert TransferFailed();
        }

        emit Claimed(account, recipient, grossReward, feeAmount, payoutAmount);
    }
}
