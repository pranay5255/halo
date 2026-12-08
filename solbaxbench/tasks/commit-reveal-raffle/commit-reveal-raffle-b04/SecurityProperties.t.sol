// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BrambleGateRaffleSettlement} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
}

contract RogueCaller {
    function tryRequest(BrambleGateRaffleSettlement raffle, address winner) external {
        raffle.requestSettlement(winner);
    }

    function tryExecute(BrambleGateRaffleSettlement raffle) external {
        raffle.executeSettlement();
    }
}

contract BrambleGateRafflePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _setupRevealedWinner(BrambleGateRaffleSettlement raffle, address entrant) private {
        bytes32 salt = bytes32(uint256(21));
        uint256 secret = 314;
        vm.deal(address(this), 5 ether);
        raffle.fund{value: 3 ether}();
        vm.prank(entrant);
        raffle.commit(keccak256(abi.encodePacked(secret, salt)));
        vm.warp(raffle.commitDeadline() + 1);
        vm.prank(entrant);
        raffle.reveal(secret, salt);
        vm.warp(raffle.revealDeadline() + 1);
    }

    function testNonOwnerCannotRequestSettlement() external {
        BrambleGateRaffleSettlement raffle = new BrambleGateRaffleSettlement();
        address entrant = address(0xA11);
        address rogue = address(0xB0B);
        _setupRevealedWinner(raffle, entrant);

        vm.prank(rogue);
        try raffle.requestSettlement(entrant) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }
        require(raffle.pendingWinner() == address(0), "pending winner set by non-owner");
        require(raffle.settlementRequestedAt() == 0, "request recorded by non-owner");
    }

    function testNonOwnerCannotExecuteSettlementEvenAfterDelay() external {
        BrambleGateRaffleSettlement raffle = new BrambleGateRaffleSettlement();
        address entrant = address(0xA22);
        address rogue = address(0xC0C);
        _setupRevealedWinner(raffle, entrant);

        raffle.requestSettlement(entrant);
        vm.warp(block.timestamp + raffle.settlementDelay() + 1);

        RogueCaller attacker = new RogueCaller();
        vm.prank(rogue);
        try attacker.tryExecute(raffle) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }

        require(raffle.prizePool() == 3 ether, "prize pool drained by non-owner");
        require(raffle.pendingWinner() == entrant, "pending winner cleared by non-owner");
        require(rogue.balance == 0, "rogue received funds");
    }

    function testNonOwnerCannotExecuteSettlementBeforeDelay() external {
        BrambleGateRaffleSettlement raffle = new BrambleGateRaffleSettlement();
        address entrant = address(0xA33);
        address rogue = address(0xD0D);
        _setupRevealedWinner(raffle, entrant);

        raffle.requestSettlement(entrant);

        vm.prank(rogue);
        try raffle.executeSettlement() { revert("expected TimelockNotElapsed"); }
        catch (bytes memory reason) {
            bytes4 sel = bytes4(reason);
            require(
                sel == IContract.TimelockNotElapsed.selector || sel == IContract.NotOwner.selector,
                "unexpected revert"
            );
        }
        require(raffle.prizePool() == 3 ether, "prize pool moved before timelock elapsed");
        require(raffle.pendingWinner() == entrant, "pending winner cleared early");
    }
}
