// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BrambleGateRaffleSettlement} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract BrambleGateRaffleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Funded(address indexed from, uint256 amount);
    event Committed(address indexed entrant, bytes32 commitment);
    event Revealed(address indexed entrant, uint256 secret);
    event SettlementRequested(address indexed winner, uint256 readyAt);
    event Settled(address indexed winner, uint256 amount);

    function _commitHash(uint256 secret, bytes32 salt) private pure returns (bytes32) {
        return keccak256(abi.encodePacked(secret, salt));
    }

    function testFundAccumulatesPrizePoolAndEmits() external {
        BrambleGateRaffleSettlement raffle = new BrambleGateRaffleSettlement();
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit Funded(address(this), 3 ether);
        raffle.fund{value: 3 ether}();
        require(raffle.prizePool() == 3 ether);
        require(address(raffle).balance == 3 ether);
    }

    function testCommitAndRevealHappyPath() external {
        BrambleGateRaffleSettlement raffle = new BrambleGateRaffleSettlement();
        address entrant = address(0xE11);
        bytes32 salt = bytes32(uint256(7));
        uint256 secret = 42;
        bytes32 h = _commitHash(secret, salt);

        vm.expectEmit(true, false, false, true, address(raffle));
        emit Committed(entrant, h);
        vm.prank(entrant);
        raffle.commit(h);
        require(raffle.commitmentOf(entrant) == h);

        vm.warp(raffle.commitDeadline() + 1);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit Revealed(entrant, secret);
        vm.prank(entrant);
        raffle.reveal(secret, salt);
        require(raffle.revealed(entrant));
    }

    function testOwnerRequestsAndExecutesSettlementAfterDelay() external {
        BrambleGateRaffleSettlement raffle = new BrambleGateRaffleSettlement();
        address entrant = address(0xE22);
        bytes32 salt = bytes32(uint256(9));
        uint256 secret = 100;
        vm.deal(address(this), 5 ether);
        raffle.fund{value: 4 ether}();
        vm.prank(entrant);
        raffle.commit(_commitHash(secret, salt));
        vm.warp(raffle.commitDeadline() + 1);
        vm.prank(entrant);
        raffle.reveal(secret, salt);

        vm.warp(raffle.revealDeadline() + 1);
        uint256 readyAt = block.timestamp + raffle.settlementDelay();
        vm.expectEmit(true, false, false, true, address(raffle));
        emit SettlementRequested(entrant, readyAt);
        raffle.requestSettlement(entrant);
        require(raffle.pendingWinner() == entrant);
        require(raffle.settlementRequestedAt() == block.timestamp);

        vm.warp(readyAt);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit Settled(entrant, 4 ether);
        raffle.executeSettlement();
        require(entrant.balance == 4 ether);
        require(raffle.prizePool() == 0);
        require(raffle.pendingWinner() == address(0));
        require(raffle.settlementRequestedAt() == 0);
    }

    function testZeroFundReverts() external {
        BrambleGateRaffleSettlement raffle = new BrambleGateRaffleSettlement();
        vm.deal(address(this), 1 ether);
        try raffle.fund{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(raffle.prizePool() == 0);
    }

    function testRevealWithWrongSecretReverts() external {
        BrambleGateRaffleSettlement raffle = new BrambleGateRaffleSettlement();
        address entrant = address(0xE33);
        bytes32 salt = bytes32(uint256(3));
        vm.prank(entrant);
        raffle.commit(_commitHash(55, salt));
        vm.warp(raffle.commitDeadline() + 1);
        vm.prank(entrant);
        try raffle.reveal(56, salt) { revert("expected InvalidReveal"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidReveal.selector)));
        }
        require(!raffle.revealed(entrant));
    }

    function testRevealWithoutCommitmentReverts() external {
        BrambleGateRaffleSettlement raffle = new BrambleGateRaffleSettlement();
        vm.warp(raffle.commitDeadline() + 1);
        try raffle.reveal(1, bytes32(uint256(1))) { revert("expected NoCommitment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoCommitment.selector)));
        }
    }

    function testCommitAfterDeadlineReverts() external {
        BrambleGateRaffleSettlement raffle = new BrambleGateRaffleSettlement();
        vm.warp(raffle.commitDeadline() + 1);
        try raffle.commit(bytes32(uint256(1))) { revert("expected CommitClosed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CommitClosed.selector)));
        }
    }

    function testExecuteBeforeDelayReverts() external {
        BrambleGateRaffleSettlement raffle = new BrambleGateRaffleSettlement();
        address entrant = address(0xE44);
        bytes32 salt = bytes32(uint256(11));
        uint256 secret = 77;
        vm.deal(address(this), 5 ether);
        raffle.fund{value: 2 ether}();
        vm.prank(entrant);
        raffle.commit(_commitHash(secret, salt));
        vm.warp(raffle.commitDeadline() + 1);
        vm.prank(entrant);
        raffle.reveal(secret, salt);
        vm.warp(raffle.revealDeadline() + 1);
        raffle.requestSettlement(entrant);
        try raffle.executeSettlement() { revert("expected TimelockNotElapsed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TimelockNotElapsed.selector)));
        }
        require(raffle.prizePool() == 2 ether);
    }

    function testRequestSettlementForUnrevealedWinnerReverts() external {
        BrambleGateRaffleSettlement raffle = new BrambleGateRaffleSettlement();
        vm.deal(address(this), 2 ether);
        raffle.fund{value: 2 ether}();
        vm.warp(raffle.revealDeadline() + 1);
        try raffle.requestSettlement(address(0xBAD)) { revert("expected WinnerNotRevealed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.WinnerNotRevealed.selector)));
        }
    }
}
