// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LanternSavingsShareFund} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract LanternSavingsShareFundFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event DepositRecorded(address indexed recipient, uint64 amount, uint256 shares);

    function testInitialDepositMintsWholeSharesAndEmits() external {
        LanternSavingsShareFund ledger = new LanternSavingsShareFund();
        vm.expectEmit(true, false, false, true, address(ledger));
        emit DepositRecorded(address(this), 60, 60);
        require(ledger.deposit(60, address(this)) == 60);
        require(ledger.sharesOf(address(this)) == 60 && ledger.totalShares() == 60);
    }

    function testPartialRedemptionReducesSupply() external {
        LanternSavingsShareFund ledger = new LanternSavingsShareFund();
        ledger.deposit(110, address(this));
        require(ledger.redeem(40) == 40);
        require(ledger.totalShares() == 70);
    }

    function testZeroDepositLeavesPoolEmpty() external {
        LanternSavingsShareFund ledger = new LanternSavingsShareFund();
        try ledger.deposit(0, address(this)) returns (uint256) { revert("expected InvalidAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidAmount.selector)));
        }
        require(ledger.totalShares() == 0);
    }

    function testAuthorizedHolderMayRedeemEntirePosition() external {
        LanternSavingsShareFund ledger = new LanternSavingsShareFund();
        ledger.deposit(20, address(this));
        ledger.redeem(20);
        require(ledger.sharesOf(address(this)) == 0 && ledger.totalShares() == 0);
    }
}
