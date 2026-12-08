// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CloverBatchRaffle} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract CloverBatchRaffleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event RoundOpened(uint256 indexed roundId, uint256 entryFee, uint64 commitDeadline, uint64 revealDeadline);
    event EntryCommitted(uint256 indexed roundId, uint256 indexed entryId, address indexed account, bytes32 commitment);
    event EntryRevealed(uint256 indexed roundId, uint256 indexed entryId, address indexed account, bytes32 secret);
    event RoundSettled(uint256 indexed roundId, address indexed winner, uint256 prize, uint256 revealedCount, bytes32 finalSeed);

    receive() external payable {}

    function _commit(address account, uint256 roundId, bytes32 secret) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(account, roundId, secret));
    }

    function _open(CloverBatchRaffle raffle) internal returns (uint64 c, uint64 r) {
        c = uint64(block.timestamp + 10);
        r = uint64(block.timestamp + 20);
        raffle.openRound(1 ether, c, r);
    }

    function _single(bytes32 v) internal pure returns (bytes32[] memory arr) {
        arr = new bytes32[](1);
        arr[0] = v;
    }

    function _singleId(uint256 v) internal pure returns (uint256[] memory arr) {
        arr = new uint256[](1);
        arr[0] = v;
    }

    function testOpenRoundEmitsAndStoresRound() external {
        CloverBatchRaffle raffle = new CloverBatchRaffle();
        uint64 c = uint64(block.timestamp + 10);
        uint64 r = uint64(block.timestamp + 20);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit RoundOpened(1, 1 ether, c, r);
        raffle.openRound(1 ether, c, r);
        require(raffle.currentRoundId() == 1, "id");
        require(raffle.organizer() == address(this), "org");
        (uint256 fee, uint64 c2, uint64 r2,,,,,,) = raffle.getRound(1);
        require(fee == 1 ether && c2 == c && r2 == r, "round");
    }

    function testBatchEnterCreatesSeveralEntriesAndEmits() external {
        CloverBatchRaffle raffle = new CloverBatchRaffle();
        _open(raffle);
        bytes32[] memory commits = new bytes32[](2);
        commits[0] = _commit(address(this), 1, bytes32(uint256(1)));
        commits[1] = _commit(address(this), 1, bytes32(uint256(2)));
        vm.deal(address(this), 2 ether);
        vm.expectEmit(true, true, true, true, address(raffle));
        emit EntryCommitted(1, 1, address(this), commits[0]);
        raffle.batchEnter{value: 2 ether}(commits);
        require(raffle.totalEntries(1) == 2, "count");
        (uint256 roundId1, address owner1, bytes32 commitment1, bool revealed1) = raffle.getEntry(1);
        require(roundId1 == 1 && owner1 == address(this) && commitment1 == commits[0] && !revealed1, "entry1");
    }

    function testBatchRevealMarksEntriesAndUpdatesSeed() external {
        CloverBatchRaffle raffle = new CloverBatchRaffle();
        (uint64 c,) = _open(raffle);
        bytes32 s1 = bytes32(uint256(11));
        bytes32 s2 = bytes32(uint256(22));
        bytes32[] memory commits = new bytes32[](2);
        commits[0] = _commit(address(this), 1, s1);
        commits[1] = _commit(address(this), 1, s2);
        vm.deal(address(this), 2 ether);
        raffle.batchEnter{value: 2 ether}(commits);
        vm.warp(c + 1);
        uint256[] memory ids = new uint256[](2);
        ids[0] = 1;
        ids[1] = 2;
        bytes32[] memory secrets = new bytes32[](2);
        secrets[0] = s1;
        secrets[1] = s2;
        vm.expectEmit(true, true, true, true, address(raffle));
        emit EntryRevealed(1, 1, address(this), s1);
        raffle.batchReveal(ids, secrets);
        (, , , bool revealed1) = raffle.getEntry(1);
        (, , , bool revealed2) = raffle.getEntry(2);
        require(revealed1 && revealed2, "revealed");
        (, , , , , , , uint256 revealedCount, bytes32 seed) = raffle.getRound(1);
        bytes32 expected = keccak256(abi.encodePacked(bytes32(0), uint256(1), s1));
        expected = keccak256(abi.encodePacked(expected, uint256(2), s2));
        require(revealedCount == 2 && seed == expected, "seed");
    }

    function testSettlePaysOnlyRevealedParticipantAndEmits() external {
        CloverBatchRaffle raffle = new CloverBatchRaffle();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        uint64 c = uint64(block.timestamp + 10);
        uint64 r = uint64(block.timestamp + 20);
        bytes32 aliceSecret = bytes32(uint256(111));
        bytes32 bobSecret = bytes32(uint256(222));
        raffle.openRound(1 ether, c, r);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        raffle.batchEnter{value: 1 ether}(_single(_commit(alice, 1, aliceSecret)));
        vm.deal(bob, 1 ether);
        vm.prank(bob);
        raffle.batchEnter{value: 1 ether}(_single(_commit(bob, 1, bobSecret)));
        vm.warp(c + 1);
        vm.prank(alice);
        raffle.batchReveal(_singleId(1), _single(aliceSecret));
        vm.warp(r + 1);
        vm.expectEmit(true, true, false, false, address(raffle));
        emit RoundSettled(1, alice, 0, 0, bytes32(0));
        raffle.settleRound();
        (, , , , bool active, bool settled, address winner, uint256 revealedCount, ) = raffle.getRound(1);
        require(!active && settled, "state");
        require(winner == alice && revealedCount == 1, "winner");
        require(alice.balance == 2 ether, "paid");
    }

    function testSettleWithoutRevealsPaysOrganizer() external {
        CloverBatchRaffle raffle = new CloverBatchRaffle();
        address alice = address(0xCAFE);
        (, uint64 r) = _open(raffle);
        bytes32[] memory commits = new bytes32[](2);
        commits[0] = _commit(alice, 1, bytes32(uint256(1)));
        commits[1] = _commit(alice, 1, bytes32(uint256(2)));
        vm.deal(alice, 2 ether);
        vm.prank(alice);
        raffle.batchEnter{value: 2 ether}(commits);
        uint256 beforeBal = address(this).balance;
        vm.warp(r + 1);
        raffle.settleRound();
        require(address(this).balance == beforeBal + 2 ether, "organizer paid");
        (, , , , bool active, bool settled, address winner, uint256 revealedCount, ) = raffle.getRound(1);
        require(!active && settled && winner == address(this) && revealedCount == 0, "settled");
    }

    function testWrongValueReverts() external {
        CloverBatchRaffle raffle = new CloverBatchRaffle();
        _open(raffle);
        bytes32[] memory commits = new bytes32[](2);
        commits[0] = bytes32(uint256(1));
        commits[1] = bytes32(uint256(2));
        vm.deal(address(this), 1 ether);
        try raffle.batchEnter{value: 1 ether}(commits) {
            revert("expected WrongValue");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.WrongValue.selector)), "revert");
        }
    }

    function testRevealByNonOwnerReverts() external {
        CloverBatchRaffle raffle = new CloverBatchRaffle();
        address alice = address(0xAA01);
        (uint64 c,) = _open(raffle);
        bytes32 secret = bytes32(uint256(7));
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        raffle.batchEnter{value: 1 ether}(_single(_commit(alice, 1, secret)));
        vm.warp(c + 1);
        try raffle.batchReveal(_singleId(1), _single(secret)) {
            revert("expected NotEntryOwner");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotEntryOwner.selector)), "revert");
        }
    }

    function testNonOrganizerOpenRoundReverts() external {
        CloverBatchRaffle raffle = new CloverBatchRaffle();
        vm.prank(address(0xBAD));
        try raffle.openRound(1 ether, uint64(block.timestamp + 10), uint64(block.timestamp + 20)) {
            revert("expected NotOrganizer");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOrganizer.selector)), "revert");
        }
    }
}
