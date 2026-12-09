// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HarrowgateDecayLedger} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract HarrowgateDecayLedgerPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testDecayRoundsDownDuringFinalSecond() external {
        HarrowgateDecayLedger ledger = new HarrowgateDecayLedger();
        address voter = address(0xA001);
        uint256 amount = 365;
        _openLock(ledger, voter, amount, 100000);

        vm.warp(100001 + 365 days - 1);
        require(ledger.currentWeight(voter) == 0, "decay must round down");
        require(ledger.weightAt(voter, block.timestamp) == 0, "past weight must use the same decay");
    }

    function testWidePrincipalKeepsCheckpointWeight() external {
        HarrowgateDecayLedger ledger = new HarrowgateDecayLedger();
        address voter = address(0xA002);
        uint256 amount = uint256(type(uint64).max) + 1;
        _openLock(ledger, voter, amount, 200000);

        require(_recordedWeight(ledger, voter) == amount, "checkpoint weight must equal principal");
        require(ledger.totalWeight() == amount, "aggregate weight must retain principal");
        require(ledger.currentWeight(voter) == amount, "initial weight must equal principal");
        require(ledger.weightAt(voter, 200001) == amount, "past checkpoint must retain initial weight");
    }

    function _openLock(HarrowgateDecayLedger ledger, address voter, uint256 amount, uint256 requestTime) private {
        vm.deal(voter, amount);
        vm.warp(requestTime);
        vm.prank(voter);
        ledger.requestLock{value: amount}(voter);
        vm.warp(requestTime + 1);
        vm.prank(voter);
        ledger.executeLock();
    }

    function _recordedWeight(HarrowgateDecayLedger ledger, address voter) private view returns (uint256) {
        uint256 weight;
        (,, weight) = ledger.getCheckpoint(voter, 0);
        return weight;
    }
}
