// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MeridianMilestoneRelay} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract MeridianMilestoneRelayPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testUnprivilegedCallerCannotMarkMilestoneOrReleaseFunds() external {
        MeridianMilestoneRelay relay = new MeridianMilestoneRelay();
        vm.deal(address(this), 5 ether);
        relay.deposit{value: 5 ether}();
        relay.setAttestor(address(0x0FF1));
        address rogue = address(0x06E6);
        bytes32 milestone = keccak256("rogue-milestone");

        vm.prank(rogue);
        try relay.recordMilestone(milestone) { revert("expected NotAttestor"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAttestor.selector)));
        }

        require(!relay.isMilestoneMet(milestone), "milestone marked by unprivileged caller");

        vm.prank(rogue);
        try relay.releaseMilestone(milestone, payable(rogue), 1 ether) { revert("expected MilestoneNotMet"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotMet.selector)));
        }

        require(relay.escrowBalance() == 5 ether, "escrow funds moved without attestor approval");
        require(rogue.balance == 0, "rogue received funds");
    }

    function testOnlyAdminCanChangeAttestorAndDomains() external {
        MeridianMilestoneRelay relay = new MeridianMilestoneRelay();
        address rogue = address(0x06E6);

        vm.prank(rogue);
        try relay.setAttestor(rogue) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        vm.prank(rogue);
        try relay.setSourceDomain(3, true) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        require(relay.attestor() != rogue, "attestor changed by unprivileged caller");
        require(!relay.isSourceDomainEnabled(3), "domain enabled by unprivileged caller");
    }
}
