// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TrellisTierSplitter} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract RejectingPayee {
    receive() external payable {
        revert("reject");
    }
}

contract AcceptingPayee {
    receive() external payable {}
}

contract TrellisTierSplitterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _newSplitter(address feeCollector_, address r0, address r1, address r2) private returns (TrellisTierSplitter) {
        address[3] memory recs = [r0, r1, r2];
        uint16[3] memory shares = [uint16(5000), uint16(3000), uint16(2000)];
        return new TrellisTierSplitter(feeCollector_, recs, shares);
    }

    function testFlushPendingDoesNotBlockOtherPayeesWhenOneRejectsValue() external {
        RejectingPayee blocker = new RejectingPayee();
        AcceptingPayee r0 = new AcceptingPayee();
        AcceptingPayee r1 = new AcceptingPayee();
        AcceptingPayee r2 = new AcceptingPayee();

        TrellisTierSplitter splitter = _newSplitter(address(blocker), address(r0), address(r1), address(r2));

        vm.deal(address(this), 1 ether);
        splitter.deposit{value: 1 ether}();

        uint256 blockerOwed = splitter.pendingOf(address(blocker));
        require(blockerOwed == 0.09 ether);
        require(splitter.pendingOf(address(r0)) == 0.455 ether);
        require(splitter.pendingOf(address(r1)) == 0.273 ether);
        require(splitter.pendingOf(address(r2)) == 0.182 ether);

        try splitter.flushPending() {} catch {}

        require(address(r0).balance == 0.455 ether, "recipient zero should still be paid");
        require(address(r1).balance == 0.273 ether, "recipient one should still be paid");
        require(address(r2).balance == 0.182 ether, "recipient two should still be paid");
        require(splitter.pendingOf(address(r0)) == 0, "recipient zero pending not cleared");
        require(splitter.pendingOf(address(r1)) == 0, "recipient one pending not cleared");
        require(splitter.pendingOf(address(r2)) == 0, "recipient two pending not cleared");
        require(splitter.pendingOf(address(blocker)) == blockerOwed, "blocked payee pending changed");
        require(address(splitter).balance == blockerOwed, "contract should retain only blocked amount");
    }

    function testBlockedFlushLeavesWithdrawMyAvailableForHealthyRecipient() external {
        RejectingPayee blocker = new RejectingPayee();
        AcceptingPayee r0 = new AcceptingPayee();
        AcceptingPayee r2 = new AcceptingPayee();

        address[3] memory recs = [address(r0), address(this), address(r2)];
        uint16[3] memory shares = [uint16(5000), uint16(3000), uint16(2000)];
        TrellisTierSplitter splitter = new TrellisTierSplitter(address(blocker), recs, shares);

        vm.deal(address(this), 1 ether);
        splitter.deposit{value: 1 ether}();

        try splitter.flushPending() {} catch {}

        uint256 owed = splitter.pendingOf(address(this));
        require(owed == 0, "healthy recipient should not remain blocked");
        require(address(this).balance == 0.273 ether, "healthy recipient should already hold proceeds");
    }

    receive() external payable {}
}
