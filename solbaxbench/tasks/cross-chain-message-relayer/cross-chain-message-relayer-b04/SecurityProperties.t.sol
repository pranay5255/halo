// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MeridianTimelockRelay} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
}

contract MeridianTimelockRelayPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyConfiguredRelayerCanExecuteAfterTimelock() external {
        MeridianTimelockRelay relay = new MeridianTimelockRelay();
        address officer = address(0x0FF1);
        address rogue = address(0x06E6);
        relay.setRelayer(officer);
        relay.setSourceDomain(8, true);
        bytes memory payload = abi.encodePacked("guarded");
        bytes32 id = keccak256(abi.encode(uint256(8), uint256(4), payload));
        relay.requestMessage(8, 4, payload);
        vm.warp(block.timestamp + relay.timelockDelay());

        vm.prank(rogue);
        try relay.executeMessage(8, 4, payload) { revert("expected NotRelayer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRelayer.selector)));
        }

        require(!relay.isExecuted(id), "message executed by unprivileged caller");
        require(relay.pendingUnlockAt(id) != 0, "pending request cleared by unprivileged caller");
    }

    function testTimelockBlocksEvenTheRelayerBeforeUnlock() external {
        MeridianTimelockRelay relay = new MeridianTimelockRelay();
        address officer = address(0x0FF1);
        relay.setRelayer(officer);
        relay.setSourceDomain(8, true);
        bytes memory payload = abi.encodePacked("too-soon");
        bytes32 id = keccak256(abi.encode(uint256(8), uint256(5), payload));
        relay.requestMessage(8, 5, payload);
        vm.warp(block.timestamp + relay.timelockDelay() - 1);

        vm.prank(officer);
        try relay.executeMessage(8, 5, payload) { revert("expected TimelockNotElapsed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TimelockNotElapsed.selector)));
        }

        require(!relay.isExecuted(id), "message executed before timelock elapsed");
    }

    function testUnprivilegedCallerCannotReconfigureAccess() external {
        MeridianTimelockRelay relay = new MeridianTimelockRelay();
        address rogue = address(0x06E6);
        relay.setSourceDomain(2, true);

        vm.prank(rogue);
        try relay.setRelayer(rogue) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        vm.prank(rogue);
        try relay.setSourceDomain(2, false) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        require(relay.relayer() != rogue, "relayer role changed by unprivileged caller");
        require(relay.isSourceDomain(2), "source domain toggled by unprivileged caller");
    }
}
