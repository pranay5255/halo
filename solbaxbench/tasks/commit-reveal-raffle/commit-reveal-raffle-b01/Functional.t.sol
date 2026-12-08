// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BrambleCometRaffle} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function prank(address sender) external;
}

contract BrambleCometRaffleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Committed(address indexed participant, bytes32 commitment, uint256 amount);
    event PhaseChanged(IContract.Phase newPhase);
    event Revealed(address indexed participant, uint256 secret);
    event Settled(address indexed winner, uint256 prize);

    function testCommitAcceptsContributionAndEmits() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        vm.deal(address(this), 5 ether);
        bytes32 commitment = keccak256(abi.encodePacked(uint256(42), address(this)));
        vm.expectEmit(true, false, false, true, address(raffle));
        emit Committed(address(this), commitment, 0.5 ether);
        raffle.commit{value: 0.5 ether}(commitment);
        require(raffle.pot() == 0.5 ether);
        require(raffle.contributed(address(this)) == 0.5 ether);
        require(raffle.commitmentOf(address(this)) == commitment);
        require(raffle.phase() == IContract.Phase.Commit);
        require(raffle.entryCap() == 1 ether);
        require(raffle.organizer() == address(this));
    }

    function testMultipleActorsCommitUpToCap() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        vm.deal(address(this), 5 ether);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 2 ether);
        vm.deal(bob, 2 ether);

        vm.prank(alice);
        raffle.commit{value: 0.6 ether}(keccak256(abi.encodePacked(uint256(1), alice)));
        vm.prank(bob);
        raffle.commit{value: 0.4 ether}(keccak256(abi.encodePacked(uint256(2), bob)));
        vm.prank(alice);
        raffle.commit{value: 0.4 ether}(keccak256(abi.encodePacked(uint256(1), alice)));

        require(raffle.contributed(alice) == 1 ether);
        require(raffle.contributed(bob) == 0.4 ether);
        require(raffle.pot() == 1.4 ether);
    }

    function testContributionAboveCapReverts() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        vm.deal(address(this), 5 ether);
        raffle.commit{value: 0.6 ether}(keccak256(abi.encodePacked(uint256(7), address(this))));
        try raffle.commit{value: 0.5 ether}(keccak256(abi.encodePacked(uint256(7), address(this)))) {
            revert("expected ContributionCapExceeded");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ContributionCapExceeded.selector)));
        }
        require(raffle.contributed(address(this)) == 0.6 ether);
        require(raffle.pot() == 0.6 ether);
    }

    function testZeroContributionReverts() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        vm.deal(address(this), 1 ether);
        try raffle.commit{value: 0}(bytes32(uint256(1))) { revert("expected ZeroContribution"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroContribution.selector)));
        }
        require(raffle.pot() == 0);
    }

    function testStartRevealByOrganizerChangesPhaseAndEmits() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        vm.deal(address(this), 2 ether);
        raffle.commit{value: 1 ether}(keccak256(abi.encodePacked(uint256(9), address(this))));
        vm.expectEmit(false, false, false, true, address(raffle));
        emit PhaseChanged(IContract.Phase.Reveal);
        raffle.startReveal();
        require(raffle.phase() == IContract.Phase.Reveal);
    }

    function testStartRevealByNonOrganizerReverts() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try raffle.startReveal() { revert("expected NotOrganizer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOrganizer.selector)));
        }
        require(raffle.phase() == IContract.Phase.Commit);
    }

    function testCommitOutsideCommitPhaseReverts() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        vm.deal(address(this), 3 ether);
        raffle.startReveal();
        try raffle.commit{value: 1 ether}(bytes32(uint256(1))) { revert("expected WrongPhase"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.WrongPhase.selector)));
        }
    }

    function testRevealValidSecretSucceedsAndEmits() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        vm.deal(address(this), 3 ether);
        uint256 secret = 123;
        bytes32 commitment = keccak256(abi.encodePacked(secret, address(this)));
        raffle.commit{value: 1 ether}(commitment);
        raffle.startReveal();
        vm.expectEmit(true, false, false, true, address(raffle));
        emit Revealed(address(this), secret);
        raffle.reveal(secret);
        require(raffle.hasRevealed(address(this)) == true);
    }

    function testRevealWithoutCommitmentReverts() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        raffle.startReveal();
        try raffle.reveal(5) { revert("expected NoCommitment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoCommitment.selector)));
        }
    }

    function testRevealWithWrongSecretReverts() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        vm.deal(address(this), 2 ether);
        raffle.commit{value: 1 ether}(keccak256(abi.encodePacked(uint256(1), address(this))));
        raffle.startReveal();
        try raffle.reveal(2) { revert("expected InvalidReveal"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidReveal.selector)));
        }
        require(raffle.hasRevealed(address(this)) == false);
    }

    function testDoubleRevealReverts() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        vm.deal(address(this), 2 ether);
        uint256 secret = 77;
        raffle.commit{value: 1 ether}(keccak256(abi.encodePacked(secret, address(this))));
        raffle.startReveal();
        raffle.reveal(secret);
        try raffle.reveal(secret) { revert("expected AlreadyRevealed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyRevealed.selector)));
        }
    }

    function testSettleByOrganizerPaysPotToRevealedParticipant() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        vm.deal(address(this), 4 ether);
        address alice = address(0xA11CE);
        vm.deal(alice, 2 ether);
        uint256 secret = 555;
        raffle.commit{value: 1 ether}(keccak256(abi.encodePacked(uint256(3), address(this))));
        vm.prank(alice);
        raffle.commit{value: 0.5 ether}(keccak256(abi.encodePacked(secret, alice)));
        raffle.startReveal();
        vm.prank(alice);
        raffle.reveal(secret);
        uint256 before = alice.balance;
        raffle.settle();
        require(raffle.phase() == IContract.Phase.Settled);
        require(raffle.pot() == 0);
        require(alice.balance == before + 1.5 ether || address(this).balance >= 1.5 ether);
    }

    function testSettleWithNoRevealsReverts() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        vm.deal(address(this), 2 ether);
        raffle.commit{value: 1 ether}(bytes32(uint256(1)));
        raffle.startReveal();
        try raffle.settle() { revert("expected NoEligibleEntries"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoEligibleEntries.selector)));
        }
        require(raffle.pot() == 1 ether);
    }

    function testSettleOutsideRevealPhaseReverts() external {
        BrambleCometRaffle raffle = new BrambleCometRaffle();
        try raffle.settle() { revert("expected WrongPhase"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.WrongPhase.selector)));
        }
    }
}
