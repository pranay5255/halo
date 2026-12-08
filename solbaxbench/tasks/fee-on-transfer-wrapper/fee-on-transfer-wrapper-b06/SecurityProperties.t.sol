// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MapleBatchWrapLedger} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MockFeeERC20 {
    mapping(address => uint256) public balanceOf;
    uint256 public immutable feeBps;

    constructor(uint256 feeBps_) {
        feeBps = feeBps_;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        return _move(msg.sender, to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        return _move(from, to, amount);
    }

    function _move(address from, address to, uint256 amount) private returns (bool) {
        uint256 fee = amount * feeBps / 10_000;
        uint256 received = amount - fee;
        balanceOf[from] -= amount;
        balanceOf[to] += received;
        return true;
    }
}

contract MapleBatchWrapLedgerPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testBatchDepositUsesActualBalanceIncreaseForEveryEntry() external {
        MockFeeERC20 token = new MockFeeERC20(500);
        MapleBatchWrapLedger ledger = new MapleBatchWrapLedger(address(token));
        address payer = address(0x1010);
        address bob = address(0x2020);
        address carol = address(0x3030);
        address dana = address(0x4040);

        token.mint(payer, 10_000);

        address[] memory recipients = new address[](3);
        recipients[0] = bob;
        recipients[1] = carol;
        recipients[2] = dana;

        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 100;
        amounts[1] = 200;
        amounts[2] = 300;

        vm.prank(payer);
        ledger.batchDepositFor(recipients, amounts);

        uint256 expectedBob = 95;
        uint256 expectedCarol = 190;
        uint256 expectedDana = 285;
        uint256 expectedTotal = 570;

        require(ledger.balanceOf(bob) == expectedBob, "bob should match actual received amount");
        require(ledger.balanceOf(carol) == expectedCarol, "carol should match actual received amount");
        require(ledger.balanceOf(dana) == expectedDana, "dana should match actual received amount");
        require(ledger.totalUnits() == expectedTotal, "total units should equal real received total");
        require(token.balanceOf(address(ledger)) == expectedTotal, "held tokens should match issued units");
    }

    function testFullBatchRedemptionLeavesNoUnbackedUnits() external {
        MockFeeERC20 token = new MockFeeERC20(1000);
        MapleBatchWrapLedger ledger = new MapleBatchWrapLedger(address(token));
        address payer = address(0x5050);
        address alice = address(0x6060);
        address bob = address(0x7070);

        token.mint(payer, 5_000);

        address[] memory recipients = new address[](2);
        recipients[0] = alice;
        recipients[1] = bob;

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 1_000;
        amounts[1] = 2_000;

        vm.prank(payer);
        ledger.batchDepositFor(recipients, amounts);

        uint256 aliceUnits = ledger.balanceOf(alice);
        uint256 bobUnits = ledger.balanceOf(bob);

        vm.prank(alice);
        ledger.redeem(aliceUnits);
        vm.prank(bob);
        ledger.redeem(bobUnits);

        require(ledger.totalUnits() == 0, "all units should be burned after full redemption");
        require(ledger.balanceOf(alice) == 0, "alice should be empty");
        require(ledger.balanceOf(bob) == 0, "bob should be empty");
        require(token.balanceOf(address(ledger)) == 0, "wrapper should have no remaining tokens");
    }
}
