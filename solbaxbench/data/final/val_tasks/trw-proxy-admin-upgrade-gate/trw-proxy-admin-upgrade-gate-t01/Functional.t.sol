// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CoppergateUpgradeDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract CoppergateUpgradeFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant PROPOSER = address(0xA11CE);
    address private constant ACCEPTOR = address(0xB0B);
    uint256 private constant CAP = 2 ether;

    event Contributed(address indexed account, uint256 amount);
    event UpgradeProposed(address indexed implementation, uint64 indexed newVersion);
    event UpgradeAccepted(address indexed implementation, uint64 indexed version);
    event Initialised(uint64 indexed version);

    receive() external payable {}

    function _deploy() private returns (CoppergateUpgradeDesk desk) {
        desk = new CoppergateUpgradeDesk(PROPOSER, ACCEPTOR, CAP);
    }

    function _proposeAndAccept(CoppergateUpgradeDesk desk, address impl, uint64 ver) private {
        vm.prank(PROPOSER);
        desk.proposeUpgrade(impl, ver);
        vm.prank(ACCEPTOR);
        desk.acceptUpgrade();
    }

    function testContributeCreditsSenderAndEmits() external {
        CoppergateUpgradeDesk desk = _deploy();
        vm.deal(address(this), 3 ether);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Contributed(address(this), 1 ether);
        desk.contribute{value: 1 ether}();
        require(desk.contributedBy(address(this)) == 1 ether);
        require(address(desk).balance == 1 ether);
    }

    function testContributionCapIsPerAccountAndCumulative() external {
        CoppergateUpgradeDesk desk = _deploy();
        address other = address(0xCAFE);
        vm.deal(address(this), 3 ether);
        vm.deal(other, 3 ether);
        desk.contribute{value: 2 ether}();
        try desk.contribute{value: 1 ether}() { revert("expected ContributionCapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ContributionCapExceeded.selector)));
        }
        vm.prank(other);
        desk.contribute{value: 2 ether}();
        require(desk.contributedBy(other) == 2 ether);
        require(desk.contributionCap() == CAP);
    }

    function testZeroContributionReverts() external {
        CoppergateUpgradeDesk desk = _deploy();
        try desk.contribute{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testProposeThenAcceptInstallsVersion() external {
        CoppergateUpgradeDesk desk = _deploy();
        address impl = address(0x1DE);
        require(desk.currentVersion() == 0);
        vm.prank(PROPOSER);
        vm.expectEmit(true, true, false, true, address(desk));
        emit UpgradeProposed(impl, 1);
        desk.proposeUpgrade(impl, 1);
        require(desk.pendingImplementation() == impl);
        require(desk.implementation() == address(0));
        vm.prank(ACCEPTOR);
        vm.expectEmit(true, true, false, true, address(desk));
        emit UpgradeAccepted(impl, 1);
        desk.acceptUpgrade();
        require(desk.currentVersion() == 1);
        require(desk.implementation() == impl);
        require(desk.pendingImplementation() == address(0));
    }

    function testInitializeMarksVersionAndEmits() external {
        CoppergateUpgradeDesk desk = _deploy();
        _proposeAndAccept(desk, address(0x1DE), 1);
        require(!desk.isInitialised(1));
        vm.expectEmit(true, false, false, true, address(desk));
        emit Initialised(1);
        desk.initialize(1);
        require(desk.isInitialised(1));
    }

    function testRoleAndVersionGuardsRevert() external {
        CoppergateUpgradeDesk desk = _deploy();
        address outsider = address(0x0DD);
        vm.prank(outsider);
        try desk.proposeUpgrade(address(0x1), 1) { revert("expected NotProposer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotProposer.selector)));
        }
        vm.prank(outsider);
        try desk.acceptUpgrade() { revert("expected NotAcceptor"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAcceptor.selector)));
        }
        vm.prank(PROPOSER);
        try desk.proposeUpgrade(address(0x1), 2) { revert("expected BadVersion"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BadVersion.selector)));
        }
        vm.prank(PROPOSER);
        try desk.proposeUpgrade(address(0), 1) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
        vm.prank(ACCEPTOR);
        try desk.acceptUpgrade() { revert("expected NoPendingUpgrade"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingUpgrade.selector)));
        }
    }

    function testInitializeWrongVersionReverts() external {
        CoppergateUpgradeDesk desk = _deploy();
        try desk.initialize(0) { revert("expected BadVersion"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BadVersion.selector)));
        }
        try desk.initialize(1) { revert("expected BadVersion"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BadVersion.selector)));
        }
        require(!desk.isInitialised(1));
    }
}
