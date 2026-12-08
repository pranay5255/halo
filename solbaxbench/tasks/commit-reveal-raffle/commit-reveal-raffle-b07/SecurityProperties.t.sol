// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ZephyrGateRaffle} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract ZephyrGateRafflePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRogueCallerCannotRecordMilestone() external {
        ZephyrGateRaffle raffle = new ZephyrGateRaffle();
        vm.deal(address(this), 1 ether);
        bytes32 secret = bytes32(uint256(0x51DE));
        raffle.contribute{value: raffle.entryFee()}(keccak256(abi.encodePacked(secret, address(this))));
        raffle.reveal(secret);

        address rogue = address(0x06E6);
        vm.prank(rogue);
        try raffle.recordMilestone(keccak256("launch"), true) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }

        require(!raffle.milestoneMet(), "milestone flag changed by unprivileged caller");
        require(raffle.operator() != rogue, "operator role changed by unprivileged caller");
    }

    function testRogueCallerCannotUnlockPrizeWithoutMilestone() external {
        ZephyrGateRaffle raffle = new ZephyrGateRaffle();
        vm.deal(address(this), 1 ether);
        bytes32 secret = bytes32(uint256(0x9A9A));
        raffle.contribute{value: raffle.entryFee()}(keccak256(abi.encodePacked(secret, address(this))));
        raffle.reveal(secret);

        address rogue = address(0xBAD1);
        vm.prank(rogue);
        try raffle.claimPrize() { revert("expected revert for rogue claim"); }
        catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotMet.selector))
                    || keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotWinner.selector))
            );
        }
        require(raffle.prizePool() == raffle.entryFee(), "prize pool moved without authorized milestone");
    }
}
