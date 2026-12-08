// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {EmberThrone} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RogueHolder {
    function takeSeat(EmberThrone throne) external payable {
        throne.bid{value: msg.value}();
    }

    receive() external payable {
        revert("refund rejected");
    }
}

contract EmberThronePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRevertingHolderCannotFreezeTheSeat() external {
        EmberThrone throne = new EmberThrone();
        RogueHolder rogue = new RogueHolder();
        vm.deal(address(rogue), 2 ether);
        rogue.takeSeat{value: 1 ether}(throne);
        require(throne.currentHolder() == address(rogue));
        require(throne.highestBid() == 1 ether);

        address challenger = address(0xCA11);
        vm.deal(challenger, 3 ether);
        vm.prank(challenger);
        throne.bid{value: 2 ether}();

        require(throne.currentHolder() == challenger, "a higher bid must take the seat even if the previous holder rejects payment");
        require(throne.highestBid() == 2 ether, "highest bid must update");
        require(throne.totalContributed(challenger) == 2 ether, "challenger contribution must be recorded");
        require(throne.pendingRefund(address(rogue)) == 1 ether, "previous holder's refund must be recorded as claimable");
        require(address(throne).balance == throne.highestBid() + throne.pendingRefund(address(rogue)), "contract must hold the highest bid plus all recorded refunds");
    }

    function testSeatStaysActiveAfterOutbiddingRevertingHolder() external {
        EmberThrone throne = new EmberThrone();
        RogueHolder rogue = new RogueHolder();
        vm.deal(address(rogue), 2 ether);
        rogue.takeSeat{value: 1 ether}(throne);

        address first = address(0xF1257);
        address second = address(0x5EC0D);
        vm.deal(first, 3 ether);
        vm.deal(second, 4 ether);

        vm.prank(first);
        throne.bid{value: 2 ether}();
        vm.prank(second);
        throne.bid{value: 3 ether}();

        require(throne.currentHolder() == second, "later bids must keep succeeding after a reverting holder is outbid");
        require(throne.highestBid() == 3 ether, "highest bid must track the latest accepted bid");
        require(throne.pendingRefund(address(rogue)) == 1 ether, "rogue refund must remain recorded");
        require(throne.pendingRefund(first) == 2 ether, "first challenger refund must remain recorded");
        require(throne.totalContributed(second) == 3 ether, "final holder contribution must be recorded");
        require(
            address(throne).balance == throne.highestBid() + throne.pendingRefund(address(rogue)) + throne.pendingRefund(first),
            "contract balance must equal the highest bid plus all recorded refunds"
        );
    }
}
