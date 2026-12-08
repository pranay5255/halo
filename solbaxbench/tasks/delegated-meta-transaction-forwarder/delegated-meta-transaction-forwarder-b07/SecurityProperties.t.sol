// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PinnacleMilestoneForwarder} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function addr(uint256 privateKey) external returns (address);
}

contract PinnacleMilestoneForwarderPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    bytes32 private constant MILESTONE = keccak256("milestone-1");

    function testUnprivilegedCallerCannotMarkMilestoneMet() external {
        PinnacleMilestoneForwarder f = new PinnacleMilestoneForwarder();
        address depositor = vm.addr(0xA11CE);
        address recorder = address(0xBEEF);
        address rogue = address(0x06E6);
        vm.deal(depositor, 2 ether);
        f.setRecorder(recorder);
        vm.prank(depositor);
        f.depositMilestone{value: 1 ether}(MILESTONE, address(0xCAFE));

        vm.prank(rogue);
        try f.markMilestoneMet(MILESTONE) { revert("expected NotRecorder"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRecorder.selector)));
        }

        (, , , bool met) = f.depositOf(MILESTONE);
        require(!met, "milestone marked met by unprivileged caller");
    }

    function testUnprivilegedCallerCannotChangeRecorder() external {
        PinnacleMilestoneForwarder f = new PinnacleMilestoneForwarder();
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try f.setRecorder(rogue) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }
        require(f.recorder() != rogue, "recorder role changed by unprivileged caller");
    }
}
