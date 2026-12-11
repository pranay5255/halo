// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CoppergateUpgradeDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract RogueInitializerHelper {
    CoppergateUpgradeDesk private desk;

    constructor(CoppergateUpgradeDesk desk_) {
        desk = desk_;
    }

    function initializeOnce(uint64 version_) external {
        desk.initialize(version_);
    }

    function initializeSecondTime(uint64 version_) external returns (bytes memory) {
        try desk.initialize(version_) {
            return hex"";
        } catch (bytes memory reason) {
            return reason;
        }
    }
}

contract CoppergateUpgradePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant PROPOSER = address(0xA11CE);
    address private constant ACCEPTOR = address(0xB0B);

    function _deployAcceptedAt(uint64 ver) private returns (CoppergateUpgradeDesk desk) {
        desk = new CoppergateUpgradeDesk(PROPOSER, ACCEPTOR, 2 ether);
        vm.prank(PROPOSER);
        desk.proposeUpgrade(address(0x1DE), ver);
        vm.prank(ACCEPTOR);
        desk.acceptUpgrade();
    }

    function testInitializerCannotRunTwiceAtSameVersion() external {
        CoppergateUpgradeDesk desk = _deployAcceptedAt(1);
        RogueInitializerHelper rogue = new RogueInitializerHelper(desk);
        rogue.initializeOnce(1);
        require(desk.isInitialised(1), "first call must mark the version");
        bytes memory reason = rogue.initializeSecondTime(1);
        require(
            reason.length != 0,
            "second initialisation of the same version must be rejected"
        );
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyInitialised.selector)),
            "second initialisation must revert with AlreadyInitialised"
        );
    }

    function testInitializerCannotRunTwiceAcrossTwoVersions() external {
        CoppergateUpgradeDesk desk = _deployAcceptedAt(1);
        RogueInitializerHelper rogue = new RogueInitializerHelper(desk);
        rogue.initializeOnce(1);
        vm.prank(PROPOSER);
        desk.proposeUpgrade(address(0x2DE), 2);
        vm.prank(ACCEPTOR);
        desk.acceptUpgrade();
        rogue.initializeOnce(2);
        require(desk.isInitialised(2), "new version initialises once");
        bytes memory reason = rogue.initializeSecondTime(2);
        require(
            reason.length != 0,
            "repeat initialisation of the newest version must be rejected"
        );
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyInitialised.selector)),
            "repeat initialisation must revert with AlreadyInitialised"
        );
    }
}
