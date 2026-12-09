// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HollowpineVoteLock} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
}

contract HollowpineVoteLockPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function deploy() private returns (HollowpineVoteLock) {
        return new HollowpineVoteLock(address(0xA11CE), 100, 12);
    }

    function testWeightTracksExactLinearDecayInsideTerm() external {
        HollowpineVoteLock c = deploy();
        address voter = address(0xB0B);
        vm.deal(voter, 10 wei);
        vm.warp(1000);
        vm.prank(voter);
        c.lock{value: 10}(3);
        require(c.currentWeight(voter) == 10, "weight at lock time must equal the full principal");
        vm.warp(1250);
        uint256 expected = uint256(10 * 50) / 300;
        require(
            c.currentWeight(voter) == expected,
            "weight inside the final period must equal principal * remaining / term, not collapse early"
        );
        vm.prank(voter);
        c.checkpoint();
        (, uint96 stored) = c.getCheckpoint(voter, 0);
        require(stored == uint96(expected), "stored checkpoint must equal the exact current weight");
    }

    function testCheckpointRejectsWeightAboveUint96() external {
        HollowpineVoteLock c = deploy();
        address voter = address(0xB0B);
        uint256 huge = uint256(1) << 97;
        vm.deal(voter, huge);
        vm.warp(1000);
        vm.prank(voter);
        c.lock{value: huge}(4);
        require(c.currentWeight(voter) > uint256(type(uint96).max), "arrange a weight beyond the checkpoint type");
        vm.prank(voter);
        try c.checkpoint() { revert("expected WeightTooLarge"); }
        catch (bytes memory reason) {
            require(
                bytes4(reason) == IContract.WeightTooLarge.selector,
                "checkpoint must refuse weights that cannot fit the declared type"
            );
        }
        require(c.checkpointsLength(voter) == 0, "no checkpoint may be stored for the oversized weight");
    }
}
