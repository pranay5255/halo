// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MilestoneCreditEscrow} from "../src/Submission.sol";

contract MilestoneCreditEscrowPropertiesTest {
    function testApproverIsPreservedAcrossScheduledReleases() external {
        MilestoneCreditEscrow escrow = new MilestoneCreditEscrow(100);
        escrow.release(17);
        require(escrow.approver() == address(this), "original approver");
        escrow.release(24);
        require(escrow.approver() == address(this), "original approver");
    }

    function testReleasedAndAvailableCreditsConserveAllocation() external {
        uint256[3] memory releases = [uint256(17), 24, 10];
        MilestoneCreditEscrow escrow = new MilestoneCreditEscrow(100);
        for (uint256 i = 0; i < releases.length; i++) {
            escrow.release(releases[i]);
            require(escrow.released() + escrow.available() == escrow.allocation(), "credit conservation");
        }
    }
}
