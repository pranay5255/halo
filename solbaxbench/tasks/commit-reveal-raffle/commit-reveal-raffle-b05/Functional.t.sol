// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ZephyrGalaRaffle} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract ZephyrGalaRaffleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event OperatorGranted(address indexed account);
    event OperatorRevoked(address indexed account);
    event EntryFeeSet(uint256 fee);
    event PhaseOpened(IContract.Phase phase);
    event Committed(address indexed entrant, bytes32 commitment);
    event Revealed(address indexed entrant, bytes32 secret);
    event Settled(address indexed winner, uint256 prize);

    address private constant OPERATOR = address(0x0FEE);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    function _deployWithOperator() internal returns (ZephyrGalaRaffle raffle) {
        raffle = new ZephyrGalaRaffle();
        raffle.grantOperator(OPERATOR);
    }

    function _openCommit(ZephyrGalaRaffle raffle) internal {
        vm.prank(OPERATOR);
        raffle.openCommit();
    }

    function testAdminGrantsAndRevokesOperator() external {
        ZephyrGalaRaffle raffle = new ZephyrGalaRaffle();
        require(raffle.admin() == address(this));
        require(!raffle.isOperator(OPERATOR));
        vm.expectEmit(true, false, false, false, address(raffle));
        emit OperatorGranted(OPERATOR);
        raffle.grantOperator(OPERATOR);
        require(raffle.isOperator(OPERATOR));
        vm.expectEmit(true, false, false, false, address(raffle));
        emit OperatorRevoked(OPERATOR);
        raffle.revokeOperator(OPERATOR);
        require(!raffle.isOperator(OPERATOR));
    }

    function testNonAdminCannotGrantOperator() external {
        ZephyrGalaRaffle raffle = new ZephyrGalaRaffle();
        vm.prank(ALICE);
        try raffle.grantOperator(ALICE) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        require(!raffle.isOperator(ALICE));
    }

    function testNonOperatorCannotOpenCommit() external {
        ZephyrGalaRaffle raffle = new ZephyrGalaRaffle();
        vm.prank(ALICE);
        try raffle.openCommit() { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }
        require(raffle.phase() == IContract.Phase.Idle);
    }

    function testAdminSetsFeeAndZeroFeeReverts() external {
        ZephyrGalaRaffle raffle = new ZephyrGalaRaffle();
        vm.expectEmit(false, false, false, true, address(raffle));
        emit EntryFeeSet(0.02 ether);
        raffle.setEntryFee(0.02 ether);
        require(raffle.entryFee() == 0.02 ether);
        try raffle.setEntryFee(0) { revert("expected ZeroFee"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroFee.selector)));
        }
    }

    function testCommitCollectsFeeAndEmits() external {
        ZephyrGalaRaffle raffle = _deployWithOperator();
        _openCommit(raffle);
        require(raffle.phase() == IContract.Phase.Commit);
        uint256 fee = raffle.entryFee();
        bytes32 commitment = keccak256(abi.encodePacked("alice-secret", bytes32(uint256(1))));
        vm.deal(ALICE, 1 ether);
        vm.prank(ALICE);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit Committed(ALICE, commitment);
        raffle.commit{value: fee}(commitment);
        require(raffle.entryCount() == 1);
        require(raffle.commitmentOf(ALICE) == commitment);
        require(raffle.prizePool() == fee);
    }

    function testCommitWithWrongFeeReverts() external {
        ZephyrGalaRaffle raffle = _deployWithOperator();
        _openCommit(raffle);
        uint256 fee = raffle.entryFee();
        vm.deal(ALICE, 1 ether);
        vm.prank(ALICE);
        try raffle.commit{value: fee + 1}(keccak256("x")) { revert("expected IncorrectFee"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.IncorrectFee.selector)));
        }
        require(raffle.entryCount() == 0);
    }

    function testDuplicateCommitmentAcrossEntrantsReverts() external {
        ZephyrGalaRaffle raffle = _deployWithOperator();
        _openCommit(raffle);
        uint256 fee = raffle.entryFee();
        bytes32 shared = keccak256(abi.encodePacked("shared", bytes32(uint256(7))));
        vm.deal(ALICE, 1 ether);
        vm.deal(BOB, 1 ether);
        vm.prank(ALICE);
        raffle.commit{value: fee}(shared);
        vm.prank(BOB);
        try raffle.commit{value: fee}(shared) { revert("expected DuplicateCommitment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DuplicateCommitment.selector)));
        }
        require(raffle.entryCount() == 1);
    }

    function testSecondCommitBySameEntrantReverts() external {
        ZephyrGalaRaffle raffle = _deployWithOperator();
        _openCommit(raffle);
        uint256 fee = raffle.entryFee();
        vm.deal(ALICE, 2 ether);
        vm.prank(ALICE);
        raffle.commit{value: fee}(keccak256("a"));
        vm.prank(ALICE);
        try raffle.commit{value: fee}(keccak256("b")) { revert("expected AlreadyCommitted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyCommitted.selector)));
        }
    }

    function testRevealAndSettleHappyPath() external {
        ZephyrGalaRaffle raffle = _deployWithOperator();
        _openCommit(raffle);
        uint256 fee = raffle.entryFee();
        bytes32 secretA = bytes32(uint256(0xA));
        bytes32 saltA = bytes32(uint256(1));
        bytes32 secretB = bytes32(uint256(0xB));
        bytes32 saltB = bytes32(uint256(2));
        bytes32 commA = keccak256(abi.encodePacked(secretA, saltA));
        bytes32 commB = keccak256(abi.encodePacked(secretB, saltB));
        vm.deal(ALICE, 1 ether);
        vm.deal(BOB, 1 ether);
        vm.prank(ALICE);
        raffle.commit{value: fee}(commA);
        vm.prank(BOB);
        raffle.commit{value: fee}(commB);

        vm.prank(OPERATOR);
        raffle.openReveal();
        require(raffle.phase() == IContract.Phase.Reveal);

        vm.prank(ALICE);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit Revealed(ALICE, secretA);
        raffle.reveal(secretA, saltA);
        vm.prank(BOB);
        raffle.reveal(secretB, saltB);
        require(raffle.revealedCount() == 2);

        uint256 pool = raffle.prizePool();
        vm.prank(OPERATOR);
        raffle.settle();
        require(raffle.phase() == IContract.Phase.Settled);
        address w = raffle.winner();
        require(w == ALICE || w == BOB);
        require(address(raffle).balance == 0);
        require(pool == 2 * fee);
    }

    function testBadRevealReverts() external {
        ZephyrGalaRaffle raffle = _deployWithOperator();
        _openCommit(raffle);
        uint256 fee = raffle.entryFee();
        bytes32 secret = bytes32(uint256(0xA));
        bytes32 salt = bytes32(uint256(1));
        vm.deal(ALICE, 1 ether);
        vm.prank(ALICE);
        raffle.commit{value: fee}(keccak256(abi.encodePacked(secret, salt)));
        vm.prank(OPERATOR);
        raffle.openReveal();
        vm.prank(ALICE);
        try raffle.reveal(secret, bytes32(uint256(999))) { revert("expected BadReveal"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BadReveal.selector)));
        }
        require(raffle.revealedCount() == 0);
    }

    function testRevealByNonCommitterReverts() external {
        ZephyrGalaRaffle raffle = _deployWithOperator();
        _openCommit(raffle);
        vm.prank(OPERATOR);
        raffle.openReveal();
        vm.prank(ALICE);
        try raffle.reveal(bytes32(uint256(1)), bytes32(uint256(2))) { revert("expected UnknownCommitment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownCommitment.selector)));
        }
    }

    function testSettleWithoutRevealsReverts() external {
        ZephyrGalaRaffle raffle = _deployWithOperator();
        _openCommit(raffle);
        uint256 fee = raffle.entryFee();
        vm.deal(ALICE, 1 ether);
        vm.prank(ALICE);
        raffle.commit{value: fee}(keccak256("only-commit"));
        vm.prank(OPERATOR);
        raffle.openReveal();
        vm.prank(OPERATOR);
        try raffle.settle() { revert("expected NoRevealedEntries"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoRevealedEntries.selector)));
        }
        require(raffle.phase() == IContract.Phase.Reveal);
    }

    function testClaimPrizeByNonWinnerReverts() external {
        ZephyrGalaRaffle raffle = _deployWithOperator();
        _openCommit(raffle);
        uint256 fee = raffle.entryFee();
        bytes32 secret = bytes32(uint256(0xA));
        bytes32 salt = bytes32(uint256(1));
        vm.deal(ALICE, 1 ether);
        vm.prank(ALICE);
        raffle.commit{value: fee}(keccak256(abi.encodePacked(secret, salt)));
        vm.prank(OPERATOR);
        raffle.openReveal();
        vm.prank(ALICE);
        raffle.reveal(secret, salt);
        vm.prank(OPERATOR);
        raffle.settle();
        address loser = raffle.winner() == ALICE ? BOB : ALICE;
        vm.prank(loser);
        try raffle.claimPrize() { revert("expected NotWinner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotWinner.selector)));
        }
    }

    function testSettleTwiceReverts() external {
        ZephyrGalaRaffle raffle = _deployWithOperator();
        _openCommit(raffle);
        uint256 fee = raffle.entryFee();
        bytes32 secret = bytes32(uint256(0xA));
        bytes32 salt = bytes32(uint256(1));
        vm.deal(ALICE, 1 ether);
        vm.prank(ALICE);
        raffle.commit{value: fee}(keccak256(abi.encodePacked(secret, salt)));
        vm.prank(OPERATOR);
        raffle.openReveal();
        vm.prank(ALICE);
        raffle.reveal(secret, salt);
        vm.prank(OPERATOR);
        raffle.settle();
        vm.prank(OPERATOR);
        try raffle.settle() { revert("expected AlreadySettled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadySettled.selector)));
        }
    }
}
