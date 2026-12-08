// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract SolsticeTokenVesting is IContract {
    address private immutable adminValue;
    address private immutable operatorValue;
    address private immutable tokenValue;
    address private immutable beneficiaryValue;
    uint64 private immutable startValue;
    uint64 private immutable durationValue;
    uint128 private immutable allocationValue;
    bool private fundedValue;
    uint256 private releasedValue;

    constructor(address token_, address operator_, address beneficiary_, uint64 start_, uint64 duration_, uint128 allocation_) {
        if (token_ == address(0) || operator_ == address(0) || beneficiary_ == address(0) || duration_ == 0 || allocation_ == 0) revert InvalidConfig();
        adminValue = msg.sender;
        tokenValue = token_;
        operatorValue = operator_;
        beneficiaryValue = beneficiary_;
        startValue = start_;
        durationValue = duration_;
        allocationValue = allocation_;
    }

    function admin() external view override returns (address) { return adminValue; }
    function operator() external view override returns (address) { return operatorValue; }
    function token() external view override returns (address) { return tokenValue; }
    function beneficiary() external view override returns (address) { return beneficiaryValue; }
    function start() external view override returns (uint64) { return startValue; }
    function duration() external view override returns (uint64) { return durationValue; }
    function allocation() external view override returns (uint128) { return allocationValue; }
    function funded() external view override returns (bool) { return fundedValue; }
    function released() external view override returns (uint256) { return releasedValue; }

    function vested() public view override returns (uint256) {
        if (block.timestamp <= startValue) return 0;
        uint256 elapsed = block.timestamp - uint256(startValue);
        uint256 span = uint256(durationValue);
        if (elapsed >= span) return uint256(allocationValue);
        uint256 product = uint256(allocationValue) * elapsed;
        return product / span;
    }

    function fund() external override {
        if (msg.sender != adminValue) revert Unauthorized();
        if (fundedValue) revert AlreadyFunded();
        fundedValue = true;
        if (!IERC20(tokenValue).transferFrom(adminValue, address(this), allocationValue)) revert TokenTransferFailed();
        emit Funded(adminValue, allocationValue);
    }

    function release() external override {
        if (msg.sender != operatorValue) revert Unauthorized();
        if (!fundedValue) revert NotFunded();
        uint256 total = vested();
        if (total <= releasedValue) revert NothingToRelease();
        uint256 amount = total - releasedValue;
        releasedValue = total;
        if (!IERC20(tokenValue).transfer(beneficiaryValue, amount)) revert TokenTransferFailed();
        emit Released(beneficiaryValue, amount, total);
    }
}
