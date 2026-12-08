// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TrellisTierSplitter} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract TrellisTierSplitterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event PaymentAllocated(address indexed payer, uint256 grossAmount, uint256 feeAmount, uint256 netAmount);
    event PaymentReleased(address indexed payee, uint256 amount);

    receive() external payable {}

    function _newSplitter(address feeCollector_, address r0, address r1, address r2) private returns (TrellisTierSplitter) {
        address[3] memory recs = [r0, r1, r2];
        uint16[3] memory shares = [uint16(5000), uint16(3000), uint16(2000)];
        return new TrellisTierSplitter(feeCollector_, recs, shares);
    }

    function testConstructorStoresConfiguration() external {
        address feeCollector_ = address(0xFEE1);
        address r0 = address(0xA001);
        address r1 = address(0xA002);
        address r2 = address(0xA003);
        TrellisTierSplitter splitter = _newSplitter(feeCollector_, r0, r1, r2);

        require(splitter.feeCollector() == feeCollector_);
        require(splitter.recipientCount() == 3);
        require(splitter.recipientAt(0) == r0);
        require(splitter.recipientAt(1) == r1);
        require(splitter.recipientAt(2) == r2);
        require(splitter.shareBpsAt(0) == 5000);
        require(splitter.shareBpsAt(1) == 3000);
        require(splitter.shareBpsAt(2) == 2000);
    }

    function testDepositAllocatesTierOneAndEmits() external {
        address feeCollector_ = address(0xFEE2);
        address r0 = address(0xB001);
        address r1 = address(0xB002);
        address r2 = address(0xB003);
        TrellisTierSplitter splitter = _newSplitter(feeCollector_, r0, r1, r2);

        vm.deal(address(this), 1 ether);
        vm.expectEmit(true, false, false, true, address(splitter));
        emit PaymentAllocated(address(this), 1 ether, 0.09 ether, 0.91 ether);
        splitter.deposit{value: 1 ether}();

        require(splitter.totalGrossReceived() == 1 ether);
        require(splitter.totalFeesAccrued() == 0.09 ether);
        require(splitter.pendingOf(feeCollector_) == 0.09 ether);
        require(splitter.pendingOf(r0) == 0.455 ether);
        require(splitter.pendingOf(r1) == 0.273 ether);
        require(splitter.pendingOf(r2) == 0.182 ether);
        require(address(splitter).balance == 1 ether);
    }

    function testPreviewFeeMatchesCrossTierDeposit() external {
        address feeCollector_ = address(0xFEE3);
        address r0 = address(0xC001);
        address r1 = address(0xC002);
        address r2 = address(0xC003);
        TrellisTierSplitter splitter = _newSplitter(feeCollector_, r0, r1, r2);

        vm.deal(address(this), 7 ether);
        splitter.deposit{value: 4 ether}();
        require(splitter.previewFee(3 ether) == 0.19 ether);

        splitter.deposit{value: 3 ether}();

        require(splitter.totalGrossReceived() == 7 ether);
        require(splitter.totalFeesAccrued() == 0.36 ether + 0.19 ether);
        require(splitter.pendingOf(feeCollector_) == 0.55 ether);
        require(splitter.pendingOf(r0) == 3.225 ether);
        require(splitter.pendingOf(r1) == 1.935 ether);
        require(splitter.pendingOf(r2) == 1.29 ether);
    }

    function testFlushPendingPaysAllAndClearsBalances() external {
        address feeCollector_ = address(0xFEE4);
        address r0 = address(0xD001);
        address r1 = address(0xD002);
        address r2 = address(0xD003);
        TrellisTierSplitter splitter = _newSplitter(feeCollector_, r0, r1, r2);

        vm.deal(address(this), 1 ether);
        splitter.deposit{value: 1 ether}();

        uint256 feeBefore = feeCollector_.balance;
        uint256 r0Before = r0.balance;
        uint256 r1Before = r1.balance;
        uint256 r2Before = r2.balance;

        splitter.flushPending();

        require(feeCollector_.balance == feeBefore + 0.09 ether);
        require(r0.balance == r0Before + 0.455 ether);
        require(r1.balance == r1Before + 0.273 ether);
        require(r2.balance == r2Before + 0.182 ether);
        require(splitter.pendingOf(feeCollector_) == 0);
        require(splitter.pendingOf(r0) == 0);
        require(splitter.pendingOf(r1) == 0);
        require(splitter.pendingOf(r2) == 0);
        require(address(splitter).balance == 0);
    }

    function testWithdrawMyForRecipientAfterMultipleDepositors() external {
        address feeCollector_ = address(0xFEE5);
        address r1 = address(this);
        address r0 = address(0xE001);
        address r2 = address(0xE003);
        TrellisTierSplitter splitter = _newSplitter(feeCollector_, r0, r1, r2);

        address other = address(0xE999);
        vm.deal(address(this), 2 ether);
        vm.deal(other, 1 ether);

        splitter.deposit{value: 2 ether}();
        vm.prank(other);
        splitter.deposit{value: 1 ether}();

        uint256 owed = splitter.pendingOf(address(this));
        require(owed == 0.819 ether);

        vm.expectEmit(true, false, false, true, address(splitter));
        emit PaymentReleased(address(this), owed);
        splitter.withdrawMy();

        require(splitter.pendingOf(address(this)) == 0);
        require(address(this).balance == owed);
        require(address(splitter).balance == 3 ether - owed);
    }

    function testZeroDepositReverts() external {
        TrellisTierSplitter splitter = _newSplitter(address(0xFEE6), address(0xF001), address(0xF002), address(0xF003));
        try splitter.deposit{value: 0}() {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testWithdrawMyByNonPayeeReverts() external {
        TrellisTierSplitter splitter = _newSplitter(address(0xFEE7), address(0x1101), address(0x1102), address(0x1103));
        try splitter.withdrawMy() {
            revert("expected NotPayee");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotPayee.selector)));
        }
    }

    function testWithdrawMyWithNoPendingReverts() external {
        address feeCollector_ = address(0xFEE8);
        address r0 = address(this);
        address r1 = address(0x1202);
        address r2 = address(0x1203);
        TrellisTierSplitter splitter = _newSplitter(feeCollector_, r0, r1, r2);

        try splitter.withdrawMy() {
            revert("expected NothingPending");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingPending.selector)));
        }
    }

    function testRecipientAtOutOfBoundsReverts() external {
        TrellisTierSplitter splitter = _newSplitter(address(0xFEE9), address(0x1301), address(0x1302), address(0x1303));
        try splitter.recipientAt(3) returns (address) {
            revert("expected IndexOutOfBounds");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.IndexOutOfBounds.selector)));
        }
    }
}
