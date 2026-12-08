// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ZephyrGalaRaffle} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RogueWinner {
    ZephyrGalaRaffle private immutable raffle;
    bytes32 private immutable commitment;
    bytes32 private immutable secret;
    bytes32 private immutable salt;

    constructor(ZephyrGalaRaffle raffle_, bytes32 secret_, bytes32 salt_) {
        raffle = raffle_;
        secret = secret_;
        salt = salt_;
        commitment = keccak256(abi.encodePacked(secret_, salt_));
    }

    function enter() external payable {
        raffle.commit{value: msg.value}(commitment);
    }

    function revealSecret() external {
        raffle.reveal(secret, salt);
    }

    receive() external payable {
        revert("no ETH accepted");
    }
}

contract ZephyrGalaRafflePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant OPERATOR = address(0x0FEE);

    function testSettlementSurvivesWinnerThatRejectsPushPayment() external {
        ZephyrGalaRaffle raffle = new ZephyrGalaRaffle();
        raffle.grantOperator(OPERATOR);
        vm.prank(OPERATOR);
        raffle.openCommit();

        uint256 fee = raffle.entryFee();
        bytes32 secret = bytes32(uint256(0x5E17));
        bytes32 salt = bytes32(uint256(42));
        RogueWinner rogue = new RogueWinner(raffle, secret, salt);
        vm.deal(address(rogue), 1 ether);
        rogue.enter{value: fee}();

        vm.prank(OPERATOR);
        raffle.openReveal();
        rogue.revealSecret();
        require(raffle.revealedCount() == 1);

        uint256 pool = raffle.prizePool();
        vm.prank(OPERATOR);
        raffle.settle();

        require(raffle.phase() == IContract.Phase.Settled, "settlement must complete despite rejecting winner");
        require(raffle.winner() == address(rogue), "rogue should be the sole revealed entrant");
        require(raffle.pendingWithdrawals(address(rogue)) == pool, "prize must be held for the winner instead of bricking settlement");
        require(address(raffle).balance == pool, "funds remain escrowed for the winner");
    }

    function testPrizeIsNeverSentTwiceToWinner() external {
        ZephyrGalaRaffle raffle = new ZephyrGalaRaffle();
        raffle.grantOperator(OPERATOR);
        vm.prank(OPERATOR);
        raffle.openCommit();

        uint256 fee = raffle.entryFee();
        address alice = address(0xA11CE);
        bytes32 secret = bytes32(uint256(0xA));
        bytes32 salt = bytes32(uint256(1));
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        raffle.commit{value: fee}(keccak256(abi.encodePacked(secret, salt)));

        vm.prank(OPERATOR);
        raffle.openReveal();
        vm.prank(alice);
        raffle.reveal(secret, salt);

        uint256 pool = raffle.prizePool();
        vm.prank(OPERATOR);
        raffle.settle();
        require(raffle.winner() == alice);
        require(address(raffle).balance == 0, "EOA winner receives the push payment");
        require(raffle.pendingWithdrawals(alice) == 0);
        require(address(alice).balance == 1 ether - fee + pool, "winner paid exactly once");
    }
}
