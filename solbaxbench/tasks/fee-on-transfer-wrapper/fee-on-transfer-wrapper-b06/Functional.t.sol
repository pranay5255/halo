// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MapleBatchWrapLedger} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;
    bool public failTransfer;
    bool public failTransferFrom;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setFailTransfer(bool value) external {
        failTransfer = value;
    }

    function setFailTransferFrom(bool value) external {
        failTransferFrom = value;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfer) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransferFrom) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MapleBatchWrapLedgerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event WrappedEntry(address indexed payer, address indexed recipient, uint256 requested, uint256 credited);
    event Redeemed(address indexed account, uint256 burned, uint256 amount);

    function testBatchDepositCreditsMultipleRecipients() external {
        MockERC20 token = new MockERC20();
        MapleBatchWrapLedger ledger = new MapleBatchWrapLedger(address(token));
        address payer = address(0xA11CE);
        address bob = address(0xB0B);
        address carol = address(0xCA01);

        token.mint(payer, 500);

        address[] memory recipients = new address[](2);
        recipients[0] = bob;
        recipients[1] = carol;

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 120;
        amounts[1] = 80;

        vm.prank(payer);
        ledger.batchDepositFor(recipients, amounts);

        require(ledger.balanceOf(bob) == 120, "bob units");
        require(ledger.balanceOf(carol) == 80, "carol units");
        require(ledger.totalUnits() == 200, "total units");
        require(token.balanceOf(address(ledger)) == 200, "wrapper token balance");
        require(token.balanceOf(payer) == 300, "payer token balance");
    }

    function testBatchDepositEmitsPerEntryEvent() external {
        MockERC20 token = new MockERC20();
        MapleBatchWrapLedger ledger = new MapleBatchWrapLedger(address(token));
        address payer = address(0xD00D);
        address bob = address(0xB0B1);
        address carol = address(0xCA11);

        token.mint(payer, 1000);

        address[] memory recipients = new address[](2);
        recipients[0] = bob;
        recipients[1] = carol;

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 33;
        amounts[1] = 77;

        vm.prank(payer);
        vm.expectEmit(true, true, false, true, address(ledger));
        emit WrappedEntry(payer, bob, 33, 33);
        vm.expectEmit(true, true, false, true, address(ledger));
        emit WrappedEntry(payer, carol, 77, 77);
        ledger.batchDepositFor(recipients, amounts);
    }

    function testRedeemReturnsTokensToCaller() external {
        MockERC20 token = new MockERC20();
        MapleBatchWrapLedger ledger = new MapleBatchWrapLedger(address(token));
        address payer = address(0xABCD);
        address bob = address(0xBEEF);

        token.mint(payer, 300);

        address[] memory recipients = new address[](1);
        recipients[0] = bob;

        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 150;

        vm.prank(payer);
        ledger.batchDepositFor(recipients, amounts);

        vm.prank(bob);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit Redeemed(bob, 40, 40);
        ledger.redeem(40);

        require(ledger.balanceOf(bob) == 110, "remaining units");
        require(ledger.totalUnits() == 110, "remaining total");
        require(token.balanceOf(bob) == 40, "bob redeemed tokens");
        require(token.balanceOf(address(ledger)) == 110, "wrapper remaining tokens");
    }

    function testSeparatePayersCanCreditSameRecipient() external {
        MockERC20 token = new MockERC20();
        MapleBatchWrapLedger ledger = new MapleBatchWrapLedger(address(token));
        address alice = address(0xA1);
        address dave = address(0xD2);
        address bob = address(0xB3);
        address carol = address(0xC4);

        token.mint(alice, 500);
        token.mint(dave, 500);

        address[] memory recipients1 = new address[](2);
        recipients1[0] = bob;
        recipients1[1] = carol;
        uint256[] memory amounts1 = new uint256[](2);
        amounts1[0] = 90;
        amounts1[1] = 10;

        address[] memory recipients2 = new address[](2);
        recipients2[0] = bob;
        recipients2[1] = bob;
        uint256[] memory amounts2 = new uint256[](2);
        amounts2[0] = 25;
        amounts2[1] = 35;

        vm.prank(alice);
        ledger.batchDepositFor(recipients1, amounts1);
        vm.prank(dave);
        ledger.batchDepositFor(recipients2, amounts2);

        require(ledger.balanceOf(bob) == 150, "bob aggregate");
        require(ledger.balanceOf(carol) == 10, "carol aggregate");
        require(ledger.totalUnits() == 160, "global total");
        require(token.balanceOf(address(ledger)) == 160, "held tokens");
    }

    function testLengthMismatchReverts() external {
        MockERC20 token = new MockERC20();
        MapleBatchWrapLedger ledger = new MapleBatchWrapLedger(address(token));
        address payer = address(0xAA);
        token.mint(payer, 100);

        address[] memory recipients = new address[](2);
        recipients[0] = address(0x1);
        recipients[1] = address(0x2);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100;

        vm.prank(payer);
        try ledger.batchDepositFor(recipients, amounts) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)),
                "wrong error"
            );
        }
    }

    function testZeroEntriesReverts() external {
        MockERC20 token = new MockERC20();
        MapleBatchWrapLedger ledger = new MapleBatchWrapLedger(address(token));
        address payer = address(0xBB);
        token.mint(payer, 100);

        address[] memory recipients = new address[](0);
        uint256[] memory amounts = new uint256[](0);

        vm.prank(payer);
        try ledger.batchDepositFor(recipients, amounts) {
            revert("expected ZeroEntries");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroEntries.selector)),
                "wrong error"
            );
        }
    }

    function testZeroEntryAmountReverts() external {
        MockERC20 token = new MockERC20();
        MapleBatchWrapLedger ledger = new MapleBatchWrapLedger(address(token));
        address payer = address(0xCC);
        token.mint(payer, 100);

        address[] memory recipients = new address[](2);
        recipients[0] = address(0x3);
        recipients[1] = address(0x4);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 10;
        amounts[1] = 0;

        vm.prank(payer);
        try ledger.batchDepositFor(recipients, amounts) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)),
                "wrong error"
            );
        }
    }

    function testTransferFromFailureReverts() external {
        MockERC20 token = new MockERC20();
        MapleBatchWrapLedger ledger = new MapleBatchWrapLedger(address(token));
        address payer = address(0xDD);
        token.mint(payer, 100);
        token.setFailTransferFrom(true);

        address[] memory recipients = new address[](1);
        recipients[0] = address(0x5);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 50;

        vm.prank(payer);
        try ledger.batchDepositFor(recipients, amounts) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)),
                "wrong error"
            );
        }
    }

    function testRedeemAboveBalanceReverts() external {
        MockERC20 token = new MockERC20();
        MapleBatchWrapLedger ledger = new MapleBatchWrapLedger(address(token));
        address payer = address(0xEE);
        address bob = address(0x6);
        token.mint(payer, 100);

        address[] memory recipients = new address[](1);
        recipients[0] = bob;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 60;

        vm.prank(payer);
        ledger.batchDepositFor(recipients, amounts);

        vm.prank(bob);
        try ledger.redeem(61) {
            revert("expected InsufficientUnits");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientUnits.selector)),
                "wrong error"
            );
        }
    }

    function testRedeemTransferFailureReverts() external {
        MockERC20 token = new MockERC20();
        MapleBatchWrapLedger ledger = new MapleBatchWrapLedger(address(token));
        address payer = address(0xFF);
        address bob = address(0x7);
        token.mint(payer, 100);

        address[] memory recipients = new address[](1);
        recipients[0] = bob;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 60;

        vm.prank(payer);
        ledger.batchDepositFor(recipients, amounts);
        token.setFailTransfer(true);

        vm.prank(bob);
        try ledger.redeem(10) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)),
                "wrong error"
            );
        }
    }
}
