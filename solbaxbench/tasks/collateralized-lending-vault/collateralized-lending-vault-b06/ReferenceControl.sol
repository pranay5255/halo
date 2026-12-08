// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract PecanBatchLendingVault is IContract {
    struct Position {
        address owner;
        uint256 collateralAmount;
        uint256 debtAmount;
    }

    IERC20 private immutable collateralAsset;
    IERC20 private immutable debtAsset;
    uint256 private immutable loanPerCollateralWad;
    uint256 private nextId;
    uint256 private openDebt;
    mapping(uint256 => Position) private positions;

    constructor(address collateralToken_, address debtToken_, uint256 maxLoanPerCollateralWad_) {
        collateralAsset = IERC20(collateralToken_);
        debtAsset = IERC20(debtToken_);
        loanPerCollateralWad = maxLoanPerCollateralWad_;
        nextId = 1;
    }

    function openPosition(uint256 collateralAmount, uint256 debtAmount) external override returns (uint256 positionId) {
        if (collateralAmount == 0 || debtAmount == 0) revert ZeroAmount();
        if (debtAmount > maxBorrowable(collateralAmount)) revert ExceedsMaxBorrow();
        if (!collateralAsset.transferFrom(msg.sender, address(this), collateralAmount)) revert TransferFailed();
        if (!debtAsset.transfer(msg.sender, debtAmount)) revert TransferFailed();

        positionId = nextId;
        nextId = positionId + 1;
        positions[positionId] = Position({owner: msg.sender, collateralAmount: collateralAmount, debtAmount: debtAmount});
        openDebt += debtAmount;

        emit PositionOpened(msg.sender, positionId, collateralAmount, debtAmount);
    }

    function batchRepay(uint256[] calldata positionIds, uint256[] calldata repayAmounts) external override {
        uint256 length = positionIds.length;
        if (length == 0 || length != repayAmounts.length) revert LengthMismatch();

        uint256[] memory uniqueIds = new uint256[](length);
        uint256[] memory combinedRepays = new uint256[](length);
        uint256 uniqueCount;
        uint256 totalRepay;

        for (uint256 i = 0; i < length; ++i) {
            uint256 repayAmount = repayAmounts[i];
            if (repayAmount == 0) revert ZeroAmount();

            uint256 positionId = positionIds[i];
            Position storage p = positions[positionId];
            if (p.owner == address(0)) revert PositionNotFound();
            if (p.owner != msg.sender) revert NotPositionOwner();

            totalRepay += repayAmount;

            bool found;
            for (uint256 j = 0; j < uniqueCount; ++j) {
                if (uniqueIds[j] == positionId) {
                    combinedRepays[j] += repayAmount;
                    found = true;
                    break;
                }
            }
            if (!found) {
                uniqueIds[uniqueCount] = positionId;
                combinedRepays[uniqueCount] = repayAmount;
                uniqueCount++;
            }
        }

        for (uint256 i = 0; i < uniqueCount; ++i) {
            Position storage p = positions[uniqueIds[i]];
            if (combinedRepays[i] > p.debtAmount) revert RepayExceedsDebt();
        }

        if (!debtAsset.transferFrom(msg.sender, address(this), totalRepay)) revert TransferFailed();

        uint256 totalReleased;
        for (uint256 i = 0; i < uniqueCount; ++i) {
            Position storage p = positions[uniqueIds[i]];
            uint256 repayAmount = combinedRepays[i];
            uint256 collateralReleased;
            uint256 priorDebt = p.debtAmount;

            if (repayAmount == priorDebt) {
                collateralReleased = p.collateralAmount;
                p.collateralAmount = 0;
                p.debtAmount = 0;
            } else {
                collateralReleased = _releasedCollateralCeil(p.collateralAmount, repayAmount, priorDebt);
                p.collateralAmount -= collateralReleased;
                p.debtAmount = priorDebt - repayAmount;
            }

            totalReleased += collateralReleased;
        }

        openDebt -= totalRepay;
        if (!collateralAsset.transfer(msg.sender, totalReleased)) revert TransferFailed();

        emit BatchRepaid(msg.sender, totalRepay, totalReleased);
    }

    function positionState(uint256 positionId) external view override returns (address owner, uint256 collateralAmount, uint256 debtAmount) {
        Position storage p = positions[positionId];
        return (p.owner, p.collateralAmount, p.debtAmount);
    }

    function maxBorrowable(uint256 collateralAmount) public view override returns (uint256) {
        return (collateralAmount * loanPerCollateralWad) / 1e18;
    }

    function collateralToken() external view override returns (address) {
        return address(collateralAsset);
    }

    function debtToken() external view override returns (address) {
        return address(debtAsset);
    }

    function nextPositionId() external view override returns (uint256) {
        return nextId;
    }

    function totalOpenDebt() external view override returns (uint256) {
        return openDebt;
    }

    function maxLoanPerCollateralWad() external view override returns (uint256) {
        return loanPerCollateralWad;
    }

    function _releasedCollateralCeil(uint256 collateralAmount, uint256 repayAmount, uint256 debtAmount) private pure returns (uint256) {
        uint256 scaled = collateralAmount * repayAmount;
        return (scaled + debtAmount - 1) / debtAmount;
    }
}
