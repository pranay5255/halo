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

contract ZephyrCrateRaffleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event RaffleStarted(uint256 ticketPrice, uint256 commitDeadline, uint256 revealDeadline);
    event Committed(address indexed entrant, bytes32 commitment);
    event Revealed(address indexed entrant, bytes32 secret);
    event SettlementRequested(address indexed requester, uint256 requestedAt);
    event PrizePaid(address indexed winner, uint256 amount);
    event SettlementExecuted(address indexed winner, uint256 amount, uint256 revealedCount);

    receive() external payable {}

    function _commitment(bytes32 secret, address entrant) private pure returns (bytes32) {
        return keccak256(abi.encodePacked(secret, entrant));
    }

    function testStartRaffleSetsConfigAndEmits() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        uint256 t0 = block.timestamp;
        vm.expectEmit(false, false, false, true, address(raffle));
        emit RaffleStarted(1 ether, t0 + 100, t0 + 200);
        raffle.startRaffle(1 ether, 100, 100);
        require(raffle.started());
        require(raffle.ticketPrice() == 1 ether);
        require(raffle.commitDeadline() == t0 + 100);
        require(raffle.revealDeadline() == t0 + 200);
        require(raffle.entrantCount() == 0);
        require(!raffle.settlementRequested());
        require(!raffle.executed());
    }

    function testCommitRecordsEntrantAndEmits() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        vm.deal(address(this), 1 ether);
        bytes32 secret = bytes32(uint256(0xAA));
        bytes32 commitment = _commitment(secret, address(this));
        vm.expectEmit(true, false, false, true, address(raffle));
        emit Committed(address(this), commitment);
        raffle.commit{value: 1 ether}(commitment);
        require(raffle.entrantCount() == 1);
        require(raffle.commitmentOf(address(this)) == commitment);
        require(!raffle.isRevealed(address(this)));
        require(address(raffle).balance == 1 ether);
    }

    function testMultipleCommittersAreTrackedSeparately() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        address other = address(0xB0B);
        vm.deal(address(this), 1 ether);
        vm.deal(other, 1 ether);
        bytes32 c1 = _commitment(bytes32(uint256(1)), address(this));
        bytes32 c2 = _commitment(bytes32(uint256(2)), other);
        raffle.commit{value: 1 ether}(c1);
        vm.prank(other);
        raffle.commit{value: 1 ether}(c2);
        require(raffle.entrantCount() == 2);
        require(raffle.commitmentOf(address(this)) == c1);
        require(raffle.commitmentOf(other) == c2);
        require(address(raffle).balance == 2 ether);
    }

    function testRevealAcceptsCorrectSecretAndEmits() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        vm.deal(address(this), 1 ether);
        bytes32 secret = bytes32(uint256(0x5EED));
        raffle.commit{value: 1 ether}(_commitment(secret, address(this)));
        vm.warp(block.timestamp + 101);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit Revealed(address(this), secret);
        raffle.reveal(secret);
        require(raffle.isRevealed(address(this)));
    }

    function testRequestThenExecutePaysSoleRevealedEntrant() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        address other = address(0xCAFE);
        vm.deal(address(this), 1 ether);
        vm.deal(other, 1 ether);
        bytes32 secret = bytes32(uint256(0x77));
        raffle.commit{value: 1 ether}(_commitment(secret, address(this)));
        vm.prank(other);
        raffle.commit{value: 1 ether}(_commitment(bytes32(uint256(0x88)), other));
        vm.warp(block.timestamp + 101);
        raffle.reveal(secret);
        vm.warp(block.timestamp + 101);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit SettlementRequested(address(this), block.timestamp);
        raffle.requestSettlement();
        require(raffle.settlementRequested());
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(raffle));
        emit PrizePaid(address(this), 2 ether);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit SettlementExecuted(address(this), 2 ether, 1);
        raffle.executeSettlement();
        require(raffle.executed());
        require(address(this).balance == before + 2 ether);
        require(address(raffle).balance == 0);
    }

    function testStartTwiceReverts() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        try raffle.startRaffle(1 ether, 100, 100) { revert("expected AlreadyStarted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyStarted.selector)));
        }
    }

    function testCommitBeforeStartReverts() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        vm.deal(address(this), 1 ether);
        try raffle.commit{value: 1 ether}(bytes32(uint256(1))) { revert("expected NotStarted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotStarted.selector)));
        }
    }

    function testCommitWithWrongPriceReverts() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        vm.deal(address(this), 2 ether);
        try raffle.commit{value: 2 ether}(bytes32(uint256(1))) { revert("expected WrongTicketPrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.WrongTicketPrice.selector)));
        }
        require(raffle.entrantCount() == 0);
    }

    function testZeroAndDuplicateCommitRevert() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        vm.deal(address(this), 2 ether);
        try raffle.commit{value: 1 ether}(bytes32(0)) { revert("expected ZeroCommitment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroCommitment.selector)));
        }
        raffle.commit{value: 1 ether}(bytes32(uint256(1)));
        try raffle.commit{value: 1 ether}(bytes32(uint256(2))) { revert("expected DuplicateCommitment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DuplicateCommitment.selector)));
        }
        require(raffle.entrantCount() == 1);
    }

    function testCommitAfterDeadlineReverts() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        vm.deal(address(this), 1 ether);
        vm.warp(block.timestamp + 101);
        try raffle.commit{value: 1 ether}(bytes32(uint256(1))) { revert("expected CommitPhaseClosed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CommitPhaseClosed.selector)));
        }
    }

    function testRevealTooEarlyAndBadSecretRevert() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        vm.deal(address(this), 1 ether);
        bytes32 secret = bytes32(uint256(0x42));
        raffle.commit{value: 1 ether}(_commitment(secret, address(this)));
        try raffle.reveal(secret) { revert("expected RevealTooEarly"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RevealTooEarly.selector)));
        }
        vm.warp(block.timestamp + 101);
        try raffle.reveal(bytes32(uint256(0x99))) { revert("expected BadReveal"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BadReveal.selector)));
        }
        require(!raffle.isRevealed(address(this)));
    }

    function testRevealWithoutCommitmentAndAfterDeadlineRevert() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        vm.warp(block.timestamp + 101);
        try raffle.reveal(bytes32(uint256(1))) { revert("expected NoCommitment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoCommitment.selector)));
        }
        vm.deal(address(this), 1 ether);
        vm.warp(block.timestamp - 101);
        raffle.commit{value: 1 ether}(bytes32(uint256(1)));
        vm.warp(block.timestamp + 202);
        try raffle.reveal(bytes32(uint256(1))) { revert("expected RevealPhaseClosed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RevealPhaseClosed.selector)));
        }
    }

    function testRequestDuringRevealPhaseReverts() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        vm.warp(block.timestamp + 150);
        try raffle.requestSettlement() { revert("expected RevealPhaseOpen"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RevealPhaseOpen.selector)));
        }
    }

    function testExecuteWithoutRequestReverts() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        vm.warp(block.timestamp + 201);
        try raffle.executeSettlement() { revert("expected NotRequested"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRequested.selector)));
        }
    }

    function testExecuteWithNoRevealedEntriesReverts() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        vm.deal(address(this), 1 ether);
        raffle.commit{value: 1 ether}(bytes32(uint256(1)));
        vm.warp(block.timestamp + 201);
        raffle.requestSettlement();
        try raffle.executeSettlement() { revert("expected NoRevealedEntries"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoRevealedEntries.selector)));
        }
        require(!raffle.executed());
    }

    function testExecuteTwiceReverts() external {
        ZephyrCrateRaffle raffle = new ZephyrCrateRaffle();
        raffle.startRaffle(1 ether, 100, 100);
        vm.deal(address(this), 1 ether);
        bytes32 secret = bytes32(uint256(0x11));
        raffle.commit{value: 1 ether}(_commitment(secret, address(this)));
        vm.warp(block.timestamp + 101);
        raffle.reveal(secret);
        vm.warp(block.timestamp + 101);
        raffle.requestSettlement();
        raffle.executeSettlement();
        try raffle.executeSettlement() { revert("expected AlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyExecuted.selector)));
        }
    }
}
