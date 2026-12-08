// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BrambleCometRaffle} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RogueCaller {
    function trySettle(BrambleCometRaffle raffle) external {
        raffle.settle();
    }

    function tryStartReveal(BrambleCometRaffle raffle) external {
        raffle.startReveal();
    }
}

contract BrambleCometRafflePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testUnprivilegedCallerCannotStartReveal() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try raffle.startReveal() { revert("expected NotOrganizer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOrganizer.selector)));
        }
        require(raffle.phase() == IContract.Phase.Commit, "phase advanced by unprivileged caller");
    }

    function testUnprivilegedCallerCannotSettleOrStealPot() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        vm.deal(address(this), 4 ether);
        address alice = address(0xA11CE);
        vm.deal(alice, 2 ether);
        uint256 secret = 999;
        raffle.commit{value: 1 ether}(keccak256(abi.encodePacked(uint256(4), address(this))));
        vm.prank(alice);
        raffle.commit{value: 0.5 ether}(keccak256(abi.encodePacked(secret, alice)));
        raffle.startReveal();
        vm.prank(alice);
        raffle.reveal(secret);

        address rogue = address(0x06E6);
        uint256 rogueBefore = rogue.balance;
        vm.prank(rogue);
        try raffle.settle() { revert("expected NotOrganizer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOrganizer.selector)));
        }

        require(raffle.phase() == IContract.Phase.Reveal, "settled by unprivileged caller");
        require(raffle.pot() == 1.5 ether, "pot drained by unprivileged caller");
        require(rogue.balance == rogueBefore, "rogue received funds");
    }

    function testRogueContractCannotSettle() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        vm.deal(address(this), 3 ether);
        raffle.commit{value: 1 ether}(keccak256(abi.encodePacked(uint256(8), address(this))));
        raffle.startReveal();
        raffle.reveal(8);

        RogueCaller rogue = new RogueCaller();
        try rogue.trySettle(raffle) { revert("expected NotOrganizer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOrganizer.selector)));
        }
        require(raffle.phase() == IContract.Phase.Reveal, "settled by rogue contract");
        require(raffle.pot() == 1 ether, "pot moved by rogue contract");
    }
}
