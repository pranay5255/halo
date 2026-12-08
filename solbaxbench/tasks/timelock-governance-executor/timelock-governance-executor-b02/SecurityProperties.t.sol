// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GraniteDelayTreasury} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function warp(uint256 timestamp) external;
}

contract RejectingRecipient {
    receive() external payable { revert(); }
}

contract GraniteDelayTreasuryPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testExecutionDoesNotDependOnRecipientAcceptingCall() external {
        GraniteDelayTreasury treasury = new GraniteDelayTreasury();
        RejectingRecipient recipient = new RejectingRecipient();
        vm.deal(address(this), 1 ether);
        treasury.fund{value: 1 ether}();
        uint256 id = treasury.request(address(recipient), 1 ether);
        vm.warp(block.timestamp + 1 days);
        treasury.execute(id);
        require(treasury.creditOf(address(recipient)) == 1 ether);
        (,,, bool done) = treasury.requestInfo(id);
        require(done);
    }

    function testBatchSettlementDoesNotDependOnRecipientAcceptingEth() external {
        GraniteDelayTreasury treasury = new GraniteDelayTreasury();
        RejectingRecipient rejecting = new RejectingRecipient();
        address good = address(0x600D);
        vm.deal(address(this), 2 ether);
        treasury.fund{value: 2 ether}();
        uint256 idA = treasury.request(address(rejecting), 1 ether);
        uint256 idB = treasury.request(good, 1 ether);
        uint256[] memory ids = new uint256[](2);
        ids[0] = idA;
        ids[1] = idB;
        vm.warp(block.timestamp + 1 days);

        treasury.executeBatch(ids);

        require(treasury.creditOf(address(rejecting)) == 1 ether, "a rejecting recipient must still be credited");
        require(treasury.creditOf(good) == 1 ether, "a later operation must still settle");
        (,,, bool doneA) = treasury.requestInfo(idA);
        (,,, bool doneB) = treasury.requestInfo(idB);
        require(doneA && doneB, "both operations must be executed");
        require(address(treasury).balance == 2 ether, "settlement must not move ETH");
    }
}
