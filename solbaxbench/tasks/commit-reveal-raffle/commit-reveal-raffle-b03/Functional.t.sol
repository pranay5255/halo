// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuarryLumenXorRaffle} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function roll(uint256 newHeight) external;
    function prank(address sender) external;
    function deal(address account, uint256 newBalance) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract QuarryLumenXorRaffleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Committed(address indexed entrant, bytes32 commitment);
    event Revealed(address indexed entrant, bytes32 secret);
    event Settled(address indexed winner, uint256 prize);
    event PrizeClaimed(address indexed winner, uint256 amount);

    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant CAROL = address(0xCA201);
    bytes32 private constant S_ALICE = keccak256("alice-secret");
    bytes32 private constant S_BOB = keccak256("bob-secret");
    bytes32 private constant S_CAROL = keccak256("carol-secret");

    function _open() private returns (QuarryLumenXorRaffle raffle) {
        vm.warp(1_000_000);
        raffle = new QuarryLumenXorRaffle();
        require(raffle.commitDeadline() == 1_000_000 + 1 days);
        require(raffle.revealDeadline() == 1_000_000 + 2 days);
    }

    function _commit(QuarryLumenXorRaffle raffle, address entrant, bytes32 secret) private {
        vm.prank(entrant);
        raffle.commit(keccak256(abi.encode(entrant, secret)));
    }

    function _reveal(QuarryLumenXorRaffle raffle, address entrant, bytes32 secret) private {
        vm.prank(entrant);
        raffle.reveal(secret);
    }

    function testCommitRecordsCommitmentAndEmits() external {
        QuarryLumenXorRaffle raffle = _open();
        bytes32 commitment = keccak256(abi.encode(ALICE, S_ALICE));
        vm.prank(ALICE);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit Committed(ALICE, commitment);
        raffle.commit(commitment);
        require(raffle.commitmentOf(ALICE) == commitment);
        require(!raffle.revealedOf(ALICE));
        require(raffle.revealedCount() == 0);
    }

    function testCommitRejectsZeroAndDuplicate() external {
        QuarryLumenXorRaffle raffle = _open();
        vm.prank(ALICE);
        vm.expectRevert(IContract.ZeroCommitment.selector);
        raffle.commit(bytes32(0));
        _commit(raffle, ALICE, S_ALICE);
        vm.prank(ALICE);
        vm.expectRevert(IContract.AlreadyCommitted.selector);
        raffle.commit(keccak256(abi.encode(ALICE, S_BOB)));
    }

    function testCommitClosesAtCommitDeadline() external {
        QuarryLumenXorRaffle raffle = _open();
        vm.warp(1_000_000 + 1 days);
        vm.prank(ALICE);
        vm.expectRevert(IContract.EntryClosed.selector);
        raffle.commit(keccak256(abi.encode(ALICE, S_ALICE)));
    }

    function testRevealAcceptsMatchingSecretAndAccumulates() external {
        QuarryLumenXorRaffle raffle = _open();
        _commit(raffle, ALICE, S_ALICE);
        _commit(raffle, BOB, S_BOB);
        vm.warp(1_000_000 + 1 days);
        vm.prank(ALICE);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit Revealed(ALICE, S_ALICE);
        raffle.reveal(S_ALICE);
        _reveal(raffle, BOB, S_BOB);
        require(raffle.revealedOf(ALICE) && raffle.revealedOf(BOB));
        require(raffle.revealedCount() == 2);
        require(raffle.combinedSeed() == keccak256(abi.encode(S_ALICE ^ S_BOB)));
    }

    function testRevealRejectsWrongSecretAndRepeats() external {
        QuarryLumenXorRaffle raffle = _open();
        _commit(raffle, ALICE, S_ALICE);
        vm.warp(1_000_000 + 1 days);
        vm.prank(ALICE);
        vm.expectRevert(IContract.InvalidReveal.selector);
        raffle.reveal(S_BOB);
        _reveal(raffle, ALICE, S_ALICE);
        vm.prank(ALICE);
        vm.expectRevert(IContract.AlreadyRevealed.selector);
        raffle.reveal(S_ALICE);
        vm.prank(CAROL);
        vm.expectRevert(IContract.NothingToReveal.selector);
        raffle.reveal(S_CAROL);
    }

    function testRevealWindowBoundaries() external {
        QuarryLumenXorRaffle raffle = _open();
        _commit(raffle, ALICE, S_ALICE);
        vm.warp(1_000_000 + 1 days - 1);
        vm.prank(ALICE);
        vm.expectRevert(IContract.RevealNotOpen.selector);
        raffle.reveal(S_ALICE);
        vm.warp(1_000_000 + 2 days);
        vm.prank(ALICE);
        vm.expectRevert(IContract.RevealClosed.selector);
        raffle.reveal(S_ALICE);
    }

    function testSettleRequiresCompletedRevealPhaseAndWinner() external {
        QuarryLumenXorRaffle raffle = _open();
        _commit(raffle, ALICE, S_ALICE);
        vm.warp(1_000_000 + 2 days - 1);
        vm.expectRevert(IContract.RevealPhaseNotEnded.selector);
        raffle.settle();
        vm.warp(1_000_000 + 2 days);
        vm.expectRevert(IContract.NoWinner.selector);
        raffle.settle();
    }

    function testSettleCreditsARevealedEntrantAndRetainsEth() external {
        QuarryLumenXorRaffle raffle = _open();
        vm.deal(address(raffle), 3 ether);
        _commit(raffle, ALICE, S_ALICE);
        _commit(raffle, BOB, S_BOB);
        _commit(raffle, CAROL, S_CAROL);
        vm.warp(1_000_000 + 1 days);
        _reveal(raffle, ALICE, S_ALICE);
        _reveal(raffle, BOB, S_BOB);
        _reveal(raffle, CAROL, S_CAROL);
        vm.warp(1_000_000 + 2 days + 1);
        raffle.settle();
        require(raffle.settled());
        address selected = raffle.winner();
        require(selected == ALICE || selected == BOB || selected == CAROL);
        require(raffle.prizeOf(selected) == 3 ether);
        require(address(raffle).balance == 3 ether);
        vm.expectRevert(IContract.AlreadySettled.selector);
        raffle.settle();
    }

    function testClaimPrizePaysOnceAndRejectsEmptyCredit() external {
        QuarryLumenXorRaffle raffle = _open();
        vm.deal(address(raffle), 2 ether);
        _commit(raffle, ALICE, S_ALICE);
        vm.warp(1_000_000 + 1 days);
        _reveal(raffle, ALICE, S_ALICE);
        vm.warp(1_000_000 + 2 days + 1);
        raffle.settle();
        require(raffle.winner() == ALICE);
        uint256 before = ALICE.balance;
        vm.prank(ALICE);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit PrizeClaimed(ALICE, 2 ether);
        raffle.claimPrize();
        require(ALICE.balance == before + 2 ether);
        require(raffle.prizeOf(ALICE) == 0);
        require(address(raffle).balance == 0);
        vm.prank(ALICE);
        vm.expectRevert(IContract.NoPrize.selector);
        raffle.claimPrize();
    }
}
