// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BanyanDelayCouncil} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract BanyanDelayCouncilPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRogueCallerCannotCreatePendingTierChange() external {
        BanyanDelayCouncil council = new BanyanDelayCouncil(1 days);
        address rogue = address(0xA771);

        vm.prank(rogue);
        try council.scheduleTierChange(1, 1_000, 300) returns (uint256) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)),
                "rogue schedule did not revert NotAdmin"
            );
        }

        require(council.nextOperationId() == 1, "rogue advanced operation counter");
        (bool exists,,,,,) = council.getScheduledChange(1);
        require(!exists, "rogue created pending change");
    }

    function testRogueCannotInsertFutureFeeChangeForAdminExecution() external {
        BanyanDelayCouncil council = new BanyanDelayCouncil(7);
        address rogue = address(0xBAD5);

        vm.prank(rogue);
        try council.scheduleTierChange(1, 10_000, 999) returns (uint256) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)),
                "rogue schedule did not revert NotAdmin"
            );
        }

        vm.warp(block.timestamp + 7);

        try council.executeTierChange(1) {
            revert("expected UnknownOperation");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownOperation.selector)),
                "unexpected operation became executable"
            );
        }

        require(council.quoteFee(20_000) == 0, "rogue influenced live fee schedule");
    }
}
