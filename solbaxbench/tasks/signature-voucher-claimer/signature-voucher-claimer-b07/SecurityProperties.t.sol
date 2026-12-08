// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {TarnVoucherMilestoneClaimer} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract TarnVoucherMilestoneClaimerPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRogueCannotRecordMilestone() external {
        TarnVoucherMilestoneClaimer claimer = new TarnVoucherMilestoneClaimer(
            IERC20(address(0x1000)),
            address(0x2000),
            address(this),
            1000
        );
        address rogue = address(0x06E6);

        vm.prank(rogue);
        try claimer.recordMilestone(9) { revert("expected NotOfficer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOfficer.selector)));
        }

        require(!claimer.milestoneMet(9), "milestone recorded by rogue");
    }
}
