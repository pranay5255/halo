// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuarryLumenXorRaffle} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function roll(uint256 newHeight) external;
    function prevrandao(bytes32 newPrevrandao) external;
    function prank(address sender) external;
    function deal(address account, uint256 newBalance) external;
}

contract PrizeRejector {
    receive() external payable {
        revert("no prize");
    }
}

contract QuarryLumenXorRafflePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    bytes32 private constant S1 = keccak256("first-secret");
    bytes32 private constant S2 = keccak256("second-secret");
    bytes32 private constant S3 = keccak256("third-secret");

    function _settleAt(uint256 settlementTime, uint256 blockHeight, bytes32 randomness) private returns (address) {
        vm.warp(1_000_000);
        QuarryLumenXorRaffle raffle = new QuarryLumenXorRaffle();
        address[3] memory entrants = [address(0xA11), address(0xB0B), address(0xC0C)];
        bytes32[3] memory secrets = [S1, S2, S3];
        for (uint256 i = 0; i < entrants.length; i++) {
            vm.prank(entrants[i]);
            raffle.commit(keccak256(abi.encode(entrants[i], secrets[i])));
        }
        vm.warp(1_000_000 + 1 days);
        for (uint256 i = 0; i < entrants.length; i++) {
            vm.prank(entrants[i]);
            raffle.reveal(secrets[i]);
        }
        vm.roll(blockHeight);
        vm.prevrandao(randomness);
        vm.warp(settlementTime);
        raffle.settle();
        return raffle.winner();
    }

    function testWinnerDoesNotDependOnSettlementBlockInputs() external {
        address first = _settleAt(1_000_000 + 2 days + 1, 500, bytes32(uint256(1)));
        address second = _settleAt(1_000_000 + 2 days + 4321, 987654, bytes32(uint256(0xABCDEF)));
        address third = _settleAt(1_000_000 + 30 days, 12345, bytes32(uint256(0x7777)));
        require(second == first, "the settlement block must not change the winner");
        require(third == first, "the settlement block must not change the winner");
    }

    function testSettlementCreditsTheWinnerWithoutSendingEth() external {
        vm.warp(1_000_000);
        QuarryLumenXorRaffle raffle = new QuarryLumenXorRaffle();
        PrizeRejector rejector = new PrizeRejector();
        vm.deal(address(raffle), 1 ether);
        address[2] memory entrants = [address(rejector), address(0xB0B)];
        bytes32[2] memory secrets = [S1, S2];
        for (uint256 i = 0; i < entrants.length; i++) {
            vm.prank(entrants[i]);
            raffle.commit(keccak256(abi.encode(entrants[i], secrets[i])));
        }
        vm.warp(1_000_000 + 1 days);
        for (uint256 i = 0; i < entrants.length; i++) {
            vm.prank(entrants[i]);
            raffle.reveal(secrets[i]);
        }
        vm.warp(1_000_000 + 2 days + 1);
        raffle.settle();
        address selected = raffle.winner();
        require(raffle.settled(), "settlement must succeed even for a rejecting winner");
        require(raffle.prizeOf(selected) == 1 ether, "the prize must be credited to the winner");
        require(address(raffle).balance == 1 ether, "settlement must not move ETH");
    }
}
