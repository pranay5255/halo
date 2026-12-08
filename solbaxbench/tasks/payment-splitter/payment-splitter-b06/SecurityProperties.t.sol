// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HazelBatchSplitter} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract RejectingRecipient {
    receive() external payable {
        revert("reject");
    }
}

contract AcceptingRecipientHelper {
    receive() external payable {}
}

contract HazelBatchSplitterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testReleaseSelectedContinuesPastRecipientThatRejectsPayment() external {
        RejectingRecipient bad = new RejectingRecipient();
        AcceptingRecipientHelper good1 = new AcceptingRecipientHelper();
        AcceptingRecipientHelper good2 = new AcceptingRecipientHelper();

        address[] memory recipients = new address[](3);
        recipients[0] = address(bad);
        recipients[1] = address(good1);
        recipients[2] = address(good2);

        uint256[] memory shares = new uint256[](3);
        shares[0] = 5000;
        shares[1] = 2500;
        shares[2] = 2500;

        HazelBatchSplitter splitter = new HazelBatchSplitter(recipients, shares);
        vm.deal(address(this), 1 ether);

        uint256[] memory entries = new uint256[](1);
        entries[0] = 100 wei;
        splitter.recordBatch{value: 100 wei}(entries);

        address[] memory selected = new address[](3);
        selected[0] = address(bad);
        selected[1] = address(good1);
        selected[2] = address(good2);

        uint256 before1 = address(good1).balance;
        uint256 before2 = address(good2).balance;

        try splitter.releaseSelected(selected) {
        } catch {
            revert("releaseSelected reverted");
        }

        require(address(good1).balance == before1 + 25 wei, "good1 not paid");
        require(address(good2).balance == before2 + 25 wei, "good2 not paid");
        require(splitter.pendingOf(address(bad)) == 50 wei, "bad pending lost");
        require(splitter.pendingOf(address(good1)) == 0, "good1 still pending");
        require(splitter.pendingOf(address(good2)) == 0, "good2 still pending");
        require(splitter.totalPending() == 50 wei, "wrong total pending");
        require(address(splitter).balance == 50 wei, "wrong splitter balance");
    }

    function testReleaseSelectedLeavesRejectingRecipientPendingButPaysLaterRecipient() external {
        RejectingRecipient bad = new RejectingRecipient();
        AcceptingRecipientHelper good = new AcceptingRecipientHelper();

        address[] memory recipients = new address[](2);
        recipients[0] = address(bad);
        recipients[1] = address(good);

        uint256[] memory shares = new uint256[](2);
        shares[0] = 6000;
        shares[1] = 4000;

        HazelBatchSplitter splitter = new HazelBatchSplitter(recipients, shares);
        vm.deal(address(this), 1 ether);

        uint256[] memory entries = new uint256[](2);
        entries[0] = 10 wei;
        entries[1] = 15 wei;
        splitter.recordBatch{value: 25 wei}(entries);

        address[] memory selected = new address[](2);
        selected[0] = address(bad);
        selected[1] = address(good);

        try splitter.releaseSelected(selected) {
        } catch {
            revert("batch release reverted");
        }

        require(address(good).balance == 10 wei, "good did not receive expected amount");
        require(splitter.pendingOf(address(bad)) == 15 wei, "bad amount changed");
        require(splitter.totalPending() == 15 wei, "unexpected remainder");
    }
}
