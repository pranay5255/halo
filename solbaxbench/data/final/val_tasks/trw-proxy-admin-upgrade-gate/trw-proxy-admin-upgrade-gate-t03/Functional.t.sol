// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {JunegateTierProxy} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract JunegateTierFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant ADMIN = address(0xA11CE);
    address private constant PROPOSER = address(0xB0B5);
    address private constant GUARDIAN = address(0xC0DE);
    address private constant IMPL = address(0x1111);

    event UpgradeProposed(address indexed implementation, uint64 indexed version);
    event UpgradeAccepted(address indexed implementation, uint64 indexed version);
    event VersionInitialized(uint64 indexed version, uint256[3] rates);
    event Paused(address indexed account);
    event Unpaused(address indexed account);
    event Routed(address indexed account, uint256 amount, uint256 fee, uint256 band);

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

    function testProposeAndAcceptAfterDelay() external {
        JunegateTierProxy proxy = _deploy();
        vm.expectEmit(true, true, false, true, address(proxy));
        emit UpgradeProposed(IMPL, 1);
        vm.prank(PROPOSER);
        proxy.proposeUpgrade(IMPL, 1);
        require(proxy.pendingImplementation() == IMPL);
        require(proxy.pendingVersion() == 1);
        vm.warp(block.timestamp + 1 days);
        vm.expectEmit(true, true, false, true, address(proxy));
        emit UpgradeAccepted(IMPL, 1);
        vm.prank(ADMIN);
        proxy.acceptUpgrade();
        require(proxy.currentImplementation() == IMPL);
        require(proxy.currentVersion() == 1);
        require(proxy.pendingImplementation() == address(0));
    }

    function testInitializeSetsRatesAndEmits() external {
        JunegateTierProxy proxy = _deploy();
        _toVersionOne(proxy);
        uint256[3] memory rates = [uint256(100), 200, 300];
        vm.expectEmit(true, false, false, true, address(proxy));
        emit VersionInitialized(1, rates);
        vm.prank(ADMIN);
        proxy.initialize(1, rates);
        uint256[3] memory got = proxy.tierRates();
        require(got[0] == 100 && got[1] == 200 && got[2] == 300);
        require(proxy.isInitialized(1));
        (uint256 band, uint256 rate) = proxy.rateFor(5_000_000);
        require(band == 1 && rate == 200);
    }

    function testRouteAppliesTieredFees() external {
        JunegateTierProxy proxy = _deploy();
        _toVersionOne(proxy);
        vm.prank(ADMIN);
        proxy.initialize(1, [uint256(100), 200, 300]);
        vm.deal(address(this), 2 ether);
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(proxy));
        emit Routed(address(this), 500_000, 5_000, 0);
        proxy.route{value: 500_000}();
        proxy.route{value: 600_000}();
        require(proxy.routedVolume() == 1_100_000);
        require(proxy.collectedFees() == 17_000);
        require(address(this).balance == before - 17_000);
        require(address(proxy).balance == 17_000);
    }

    function testGuardianPauseBlocksRouting() external {
        JunegateTierProxy proxy = _deploy();
        vm.expectEmit(true, false, false, true, address(proxy));
        emit Paused(GUARDIAN);
        vm.prank(GUARDIAN);
        proxy.pause();
        require(proxy.paused());
        vm.deal(address(this), 1 ether);
        try proxy.route{value: 1}() { revert("expected EnforcedPause"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EnforcedPause.selector)));
        }
        vm.expectEmit(true, false, false, true, address(proxy));
        emit Unpaused(ADMIN);
        vm.prank(ADMIN);
        proxy.unpause();
        require(!proxy.paused());
    }

    function testProposeRejectsBadInputs() external {
        JunegateTierProxy proxy = _deploy();
        vm.prank(ADMIN);
        try proxy.proposeUpgrade(IMPL, 1) { revert("expected NotProposer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotProposer.selector)));
        }
        vm.prank(PROPOSER);
        try proxy.proposeUpgrade(address(0), 1) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
        vm.prank(PROPOSER);
        try proxy.proposeUpgrade(IMPL, 0) { revert("expected InvalidVersion"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidVersion.selector)));
        }
    }

    function testAcceptRejectsWrongCallerAndTiming() external {
        JunegateTierProxy proxy = _deploy();
        vm.prank(ADMIN);
        try proxy.acceptUpgrade() { revert("expected NothingPending"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingPending.selector)));
        }
        vm.prank(PROPOSER);
        proxy.proposeUpgrade(IMPL, 1);
        vm.prank(ADMIN);
        try proxy.acceptUpgrade() { revert("expected DelayNotServed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DelayNotServed.selector)));
        }
        vm.warp(block.timestamp + 1 days);
        vm.prank(PROPOSER);
        try proxy.acceptUpgrade() { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
    }

    function testInitializeRejectsBadInputs() external {
        JunegateTierProxy proxy = _deploy();
        _toVersionOne(proxy);
        vm.prank(ADMIN);
        try proxy.initialize(2, [uint256(1), 1, 1]) { revert("expected VersionMismatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.VersionMismatch.selector)));
        }
        vm.prank(ADMIN);
        try proxy.initialize(1, [uint256(501), 1, 1]) { revert("expected InvalidRates"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidRates.selector)));
        }
        vm.prank(ADMIN);
        proxy.initialize(1, [uint256(1), 2, 3]);
        vm.prank(ADMIN);
        try proxy.initialize(1, [uint256(1), 2, 3]) { revert("expected AlreadyInitialized"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyInitialized.selector)));
        }
    }

    function testConstructorRejectsZeroRoles() external {
        try new JunegateTierProxy(address(0), PROPOSER, GUARDIAN, address(this), 1 days) {
            revert("expected ZeroAddress");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }
}
