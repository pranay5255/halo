// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {JunegateTierProxy} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract JunegateTierPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant ADMIN = address(0xA11CE);
    address private constant PROPOSER = address(0xB0B5);
    address private constant GUARDIAN = address(0xC0DE);
    address private constant ROGUE = address(0xBAD);
    address private constant IMPL = address(0x1111);

    receive() external payable {}

    function _deploy() private returns (JunegateTierProxy proxy) {
        proxy = new JunegateTierProxy(ADMIN, PROPOSER, GUARDIAN, address(this), 1 days);
    }

    function _toVersionOne(JunegateTierProxy proxy) private {
        vm.prank(PROPOSER);
        proxy.proposeUpgrade(IMPL, 1);
        vm.warp(block.timestamp + 1 days);
        vm.prank(ADMIN);
        proxy.acceptUpgrade();
    }

    function testVersionFeeScheduleInitialisesExactlyOnce() external {
        JunegateTierProxy proxy = _deploy();
        _toVersionOne(proxy);
        vm.prank(ADMIN);
        proxy.initialize(1, [uint256(100), 200, 300]);
        require(proxy.isInitialized(1), "version 1 must be marked initialised");
        vm.prank(ADMIN);
        try proxy.initialize(1, [uint256(500), 500, 500]) {
            revert("second initialisation of the same version must not succeed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyInitialized.selector)),
                "wrong rejection reason"
            );
        }
        uint256[3] memory rates = proxy.tierRates();
        require(rates[0] == 100 && rates[1] == 200 && rates[2] == 300, "rates must be unchanged");
    }

    function testInitializerRestrictedToAdmin() external {
        JunegateTierProxy proxy = _deploy();
        _toVersionOne(proxy);
        vm.prank(ROGUE);
        try proxy.initialize(1, [uint256(500), 500, 500]) {
            revert("non-admin must not be able to set the fee schedule");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)),
                "wrong rejection reason"
            );
        }
        require(!proxy.isInitialized(1), "version must remain uninitialised");
        uint256[3] memory rates = proxy.tierRates();
        require(rates[0] == 0 && rates[1] == 0 && rates[2] == 0, "rates must remain zero");
    }

    function testGuardianCanPauseButNotSteerUpgrades() external {
        JunegateTierProxy proxy = _deploy();
        vm.prank(GUARDIAN);
        proxy.pause();
        require(proxy.paused(), "guardian pause must take effect");
        vm.prank(GUARDIAN);
        try proxy.proposeUpgrade(IMPL, 1) {
            revert("guardian must not propose upgrades");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotProposer.selector)));
        }
        vm.prank(GUARDIAN);
        try proxy.unpause() { revert("guardian must not unpause"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        require(proxy.pendingImplementation() == address(0), "no upgrade may exist without a proposer");
        require(proxy.currentVersion() == 0, "version must not advance without both steps");
    }
}
