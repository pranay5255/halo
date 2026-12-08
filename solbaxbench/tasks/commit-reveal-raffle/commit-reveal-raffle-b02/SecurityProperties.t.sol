// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ZephyrCrateRaffle} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RogueWinner {
    ZephyrCrateRaffle private immutable raffle;

    constructor(ZephyrCrateRaffle raffle_) {
        raffle = raffle_;
    }

    function revealWith(bytes32 secret) external {
        raffle.reveal(secret);
    }

    receive() external payable {
        revert("prize refused");
    }
}

contract ZephyrCrateRafflePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event PrizeUnclaimed(address indexed winner, uint256 amount);
    event SettlementExecuted(address indexed winner, uint256 amount, uint256 revealedCount);

    function _prepareRogueRaffle() private returns (ZephyrCrateRaffle raffle, RogueWinner rogue) {
        raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        rogue = new RogueWinner(raffle);
        vm.deal(address(rogue), 1 ether);
        bytes32 secret = bytes32(uint256(0x1234));
        bytes32 commitment = keccak256(abi.encodePacked(secret, address(rogue)));
        vm.prank(address(rogue));
        raffle.commit{value: 1 ether}(commitment);
        vm.warp(block.timestamp + 101);
        rogue.revealWith(secret);
        vm.warp(block.timestamp + 101);
        raffle.requestSettlement();
    }

    function testSettlementCompletesWhenWinnerRefusesPushPayment() external {
        (ZephyrCrateRaffle raffle, RogueWinner rogue) = _prepareRogueRaffle();
        uint256 heldBefore = address(raffle).balance;
        require(heldBefore == 1 ether);
        require(address(rogue).balance == 0);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit PrizeUnclaimed(address(rogue), 1 ether);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit SettlementExecuted(address(rogue), 1 ether, 1);
        raffle.executeSettlement();
        require(raffle.executed(), "settlement must finalize even if the winner refuses the payment");
        require(address(raffle).balance == heldBefore, "unclaimed prize must remain in the raffle");
        require(address(rogue).balance == 0, "refusing winner must not receive funds");
    }

    function testFinalizedSettlementCannotBeExecutedAgain() external {
        (ZephyrCrateRaffle raffle, ) = _prepareRogueRaffle();
        raffle.executeSettlement();
        require(raffle.executed());
        try raffle.executeSettlement() { revert("expected AlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyExecuted.selector)));
        }
    }
}
