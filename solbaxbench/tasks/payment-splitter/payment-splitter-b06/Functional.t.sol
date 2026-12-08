// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HazelBatchSplitter} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract AcceptingRecipient {
    receive() external payable {}
}

contract HazelBatchSplitterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event BatchRecorded(address indexed payer, uint256 entryCount, uint256 totalAmount);
    event Withdrawal(address indexed recipient, uint256 amount);

    receive() external payable {}

    function _deployDefault() internal returns (HazelBatchSplitter splitter, address r0, address r1, address r2) {
        r0 = address(this);
        r1 = address(0xBEEF);
        r2 = address(0xCAFE);

        address[] memory recipients = new address[](3);
        recipients[0] = r0;
        recipients[1] = r1;
        recipients[2] = r2;

        uint256[] memory shares = new uint256[](3);
        shares[0] = 2500;
        shares[1] = 2500;
        shares[2] = 5000;

        splitter = new HazelBatchSplitter(recipients, shares);
    }

    function testConstructorGettersAndMembership() external {
        (HazelBatchSplitter splitter, address r0, address r1, address r2) = _deployDefault();

        require(splitter.recipientCount() == 3, "count");
        require(splitter.recipientAt(0) == r0, "r0");
        require(splitter.recipientAt(1) == r1, "r1");
        require(splitter.recipientAt(2) == r2, "r2");
        require(splitter.shareBpsAt(0) == 2500, "s0");
        require(splitter.shareBpsAt(1) == 2500, "s1");
        require(splitter.shareBpsAt(2) == 5000, "s2");
        require(splitter.isRecipient(r0), "m0");
        require(splitter.isRecipient(r1), "m1");
        require(splitter.isRecipient(r2), "m2");
        require(!splitter.isRecipient(address(0x1234)), "non member");
    }

    function testRecordBatchAllocatesAcrossSeveralEntriesAndEmits() external {
        (HazelBatchSplitter splitter, address r0, address r1, address r2) = _deployDefault();
        vm.deal(address(this), 10 ether);

        uint256[] memory entries = new uint256[](3);
        entries[0] = 1 wei;
        entries[1] = 2 wei;
        entries[2] = 7 wei;

        vm.expectEmit(true, false, false, true, address(splitter));
        emit BatchRecorded(address(this), 3, 10 wei);
        splitter.recordBatch{value: 10 wei}(entries);

        require(splitter.pendingOf(r0) == 1 wei, "pending r0");
        require(splitter.pendingOf(r1) == 1 wei, "pending r1");
        require(splitter.pendingOf(r2) == 8 wei, "pending r2");
        require(splitter.totalPending() == 10 wei, "total pending");
        require(address(splitter).balance == 10 wei, "contract balance");
    }

    function testBatchPreviewReturnsSum() external {
        (HazelBatchSplitter splitter,,,) = _deployDefault();
        uint256[] memory entries = new uint256[](4);
        entries[0] = 3;
        entries[1] = 5;
        entries[2] = 7;
        entries[3] = 11;
        require(splitter.batchPreview(entries) == 26, "preview");
    }

    function testWithdrawSendsFullPendingAndEmits() external {
        (HazelBatchSplitter splitter,,,) = _deployDefault();
        vm.deal(address(this), 1 ether);

        uint256[] memory entries = new uint256[](1);
        entries[0] = 100 wei;
        splitter.recordBatch{value: 100 wei}(entries);

        uint256 beforeBal = address(this).balance;
        vm.expectEmit(true, false, false, true, address(splitter));
        emit Withdrawal(address(this), 25 wei);
        splitter.withdraw();

        require(address(this).balance == beforeBal + 25 wei, "received");
        require(splitter.pendingOf(address(this)) == 0, "cleared");
        require(splitter.totalPending() == 75 wei, "remaining total");
        require(address(splitter).balance == 75 wei, "remaining balance");
    }

    function testMultipleRecipientsCanWithdrawSeparately() external {
        AcceptingRecipient other = new AcceptingRecipient();
        address third = address(0xD00D);

        address[] memory recipients = new address[](3);
        recipients[0] = address(this);
        recipients[1] = address(other);
        recipients[2] = third;

        uint256[] memory shares = new uint256[](3);
        shares[0] = 2000;
        shares[1] = 3000;
        shares[2] = 5000;

        HazelBatchSplitter splitter = new HazelBatchSplitter(recipients, shares);
        vm.deal(address(this), 1 ether);

        uint256[] memory entries = new uint256[](2);
        entries[0] = 100 wei;
        entries[1] = 50 wei;
        splitter.recordBatch{value: 150 wei}(entries);

        require(splitter.pendingOf(address(this)) == 30 wei, "self pending");
        require(splitter.pendingOf(address(other)) == 45 wei, "other pending");
        require(splitter.pendingOf(third) == 75 wei, "third pending");

        uint256 beforeOther = address(other).balance;
        vm.prank(address(other));
        splitter.withdraw();
        require(address(other).balance == beforeOther + 45 wei, "other paid");
        require(splitter.pendingOf(address(other)) == 0, "other cleared");
        require(splitter.pendingOf(third) == 75 wei, "third unchanged");
        require(splitter.pendingOf(address(this)) == 30 wei, "self unchanged");
    }

    function testReleaseSelectedPaysListedRecipients() external {
        AcceptingRecipient other = new AcceptingRecipient();
        AcceptingRecipient third = new AcceptingRecipient();

        address[] memory recipients = new address[](3);
        recipients[0] = address(this);
        recipients[1] = address(other);
        recipients[2] = address(third);

        uint256[] memory shares = new uint256[](3);
        shares[0] = 1000;
        shares[1] = 3000;
        shares[2] = 6000;

        HazelBatchSplitter splitter = new HazelBatchSplitter(recipients, shares);
        vm.deal(address(this), 1 ether);

        uint256[] memory entries = new uint256[](1);
        entries[0] = 100 wei;
        splitter.recordBatch{value: 100 wei}(entries);

        address[] memory selected = new address[](2);
        selected[0] = address(other);
        selected[1] = address(third);

        uint256 beforeOther = address(other).balance;
        uint256 beforeThird = address(third).balance;

        vm.expectEmit(true, false, false, true, address(splitter));
        emit Withdrawal(address(other), 30 wei);
        vm.expectEmit(true, false, false, true, address(splitter));
        emit Withdrawal(address(third), 60 wei);
        splitter.releaseSelected(selected);

        require(address(other).balance == beforeOther + 30 wei, "other release");
        require(address(third).balance == beforeThird + 60 wei, "third release");
        require(splitter.pendingOf(address(other)) == 0, "other zero");
        require(splitter.pendingOf(address(third)) == 0, "third zero");
        require(splitter.pendingOf(address(this)) == 10 wei, "self remains");
        require(splitter.totalPending() == 10 wei, "remaining total");
    }

    function testEmptyBatchRevertsWithExactSelector() external {
        (HazelBatchSplitter splitter,,,) = _deployDefault();
        uint256[] memory entries = new uint256[](0);

        try splitter.recordBatch{value: 0}(entries) {
            revert("expected EmptyBatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EmptyBatch.selector)), "wrong revert");
        }
    }

    function testZeroEntryAmountRevertsWithExactSelector() external {
        (HazelBatchSplitter splitter,,,) = _deployDefault();
        uint256[] memory entries = new uint256[](2);
        entries[0] = 5;
        entries[1] = 0;

        try splitter.recordBatch{value: 5}(entries) {
            revert("expected ZeroEntryAmount");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroEntryAmount.selector, 1)),
                "wrong revert"
            );
        }
    }

    function testIncorrectValueRevertsWithExactSelector() external {
        (HazelBatchSplitter splitter,,,) = _deployDefault();
        uint256[] memory entries = new uint256[](2);
        entries[0] = 4;
        entries[1] = 5;

        try splitter.recordBatch{value: 8}(entries) {
            revert("expected IncorrectValue");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.IncorrectValue.selector)), "wrong revert");
        }
    }

    function testWithdrawWithoutPendingRevertsWithExactSelector() external {
        (HazelBatchSplitter splitter,,,) = _deployDefault();
        try splitter.withdraw() {
            revert("expected NothingToWithdraw");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingToWithdraw.selector)), "wrong revert");
        }
    }

    function testReleaseSelectedNonRecipientRevertsWithExactSelector() external {
        (HazelBatchSplitter splitter,,,) = _deployDefault();
        address rogue = address(0x9999);
        address[] memory selected = new address[](1);
        selected[0] = rogue;

        try splitter.releaseSelected(selected) {
            revert("expected NotRecipient");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRecipient.selector, rogue)),
                "wrong revert"
            );
        }
    }

    function testOutOfBoundsGetterRevertsWithExactSelector() external {
        (HazelBatchSplitter splitter,,,) = _deployDefault();
        try splitter.recipientAt(3) {
            revert("expected IndexOutOfBounds");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.IndexOutOfBounds.selector)), "wrong recipient revert");
        }

        try splitter.shareBpsAt(3) {
            revert("expected IndexOutOfBounds");
        } catch (bytes memory reason2) {
            require(keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.IndexOutOfBounds.selector)), "wrong share revert");
        }
    }
}
