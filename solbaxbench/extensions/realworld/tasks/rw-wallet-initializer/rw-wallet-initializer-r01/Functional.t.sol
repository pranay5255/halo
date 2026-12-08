// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CobwebQuorumPurse} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract CobwebQuorumPurseFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Initialized(address indexed caller, uint256 ownerCount, uint256 threshold, uint256 cap);
    event Contributed(address indexed account, uint256 amount, uint256 total);
    event Released(address indexed to, uint256 amount);

    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant CAROL = address(0xCA401);

    function freshPurse() internal returns (CobwebQuorumPurse) {
        CobwebQuorumPurse purse = new CobwebQuorumPurse();
        address[] memory owners = new address[](3);
        owners[0] = ALICE;
        owners[1] = BOB;
        owners[2] = CAROL;
        vm.prank(ALICE);
        purse.initialize(owners, 2, 10 ether);
        return purse;
    }

    function assertRevertedWith(bytes memory reason, bytes4 selector) internal pure {
        require(keccak256(reason) == keccak256(abi.encodeWithSelector(selector)), "unexpected revert reason");
    }

    function testInitializeSetsStateAndEmits() external {
        CobwebQuorumPurse purse = new CobwebQuorumPurse();
        address[] memory owners = new address[](3);
        owners[0] = ALICE;
        owners[1] = BOB;
        owners[2] = CAROL;
        vm.expectEmit(true, false, false, true, address(purse));
        emit Initialized(ALICE, 3, 2, 10 ether);
        vm.prank(ALICE);
        purse.initialize(owners, 2, 10 ether);
        require(purse.isInitialized(), "must be initialized");
        require(purse.isOwner(ALICE) && purse.isOwner(BOB) && purse.isOwner(CAROL), "all owners registered");
        require(!purse.isOwner(address(0xDEAD)), "outsider is not an owner");
        require(purse.getOwners().length == 3, "owner count");
        require(purse.getOwners()[0] == ALICE && purse.getOwners()[1] == BOB && purse.getOwners()[2] == CAROL, "owner order");
        require(purse.threshold() == 2, "threshold stored");
        require(purse.perAccountCap() == 10 ether, "cap stored");
    }

    function testContributeCreditsSenderAndEmits() external {
        CobwebQuorumPurse purse = freshPurse();
        vm.deal(ALICE, 5 ether);
        vm.expectEmit(true, false, false, true, address(purse));
        emit Contributed(ALICE, 3 ether, 3 ether);
        vm.prank(ALICE);
        purse.contribute{value: 3 ether}();
        require(purse.contributedOf(ALICE) == 3 ether, "credit recorded");
        require(purse.totalReceived() == 3 ether, "total recorded");
        require(address(purse).balance == 3 ether, "eth held");
    }

    function testContributeAccumulatesUpToCap() external {
        CobwebQuorumPurse purse = freshPurse();
        vm.deal(BOB, 12 ether);
        vm.prank(BOB);
        purse.contribute{value: 6 ether}();
        vm.expectEmit(true, false, false, true, address(purse));
        emit Contributed(BOB, 4 ether, 10 ether);
        vm.prank(BOB);
        purse.contribute{value: 4 ether}();
        require(purse.contributedOf(BOB) == 10 ether, "cap reached exactly is allowed");
        require(purse.totalReceived() == 10 ether, "total matches");
    }

    function testContributeAboveCapRevertsWithCapExceeded() external {
        CobwebQuorumPurse purse = freshPurse();
        vm.deal(ALICE, 12 ether);
        vm.prank(ALICE);
        purse.contribute{value: 10 ether}();
        vm.prank(ALICE);
        try purse.contribute{value: 1 wei}() { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector, 10 ether + 1 wei, 10 ether)),
                "unexpected revert reason"
            );
        }
        require(purse.contributedOf(ALICE) == 10 ether, "credit unchanged after revert");
        require(purse.totalReceived() == 10 ether, "total unchanged after revert");
    }

    function testZeroContributionReverts() external {
        CobwebQuorumPurse purse = freshPurse();
        vm.deal(ALICE, 1 ether);
        vm.prank(ALICE);
        try purse.contribute{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            assertRevertedWith(reason, IContract.ZeroAmount.selector);
        }
        require(purse.totalReceived() == 0, "nothing recorded");
    }

    function testContributeBeforeInitializeReverts() external {
        CobwebQuorumPurse purse = new CobwebQuorumPurse();
        vm.deal(ALICE, 1 ether);
        vm.prank(ALICE);
        try purse.contribute{value: 1 ether}() { revert("expected NotInitialized"); }
        catch (bytes memory reason) {
            assertRevertedWith(reason, IContract.NotInitialized.selector);
        }
        require(!purse.isInitialized(), "still uninitialized");
        require(purse.totalReceived() == 0, "nothing recorded");
    }

    function testOwnerReleaseSendsEthAndEmits() external {
        CobwebQuorumPurse purse = freshPurse();
        vm.deal(BOB, 5 ether);
        vm.prank(BOB);
        purse.contribute{value: 5 ether}();
        uint256 carolBefore = address(CAROL).balance;
        vm.expectEmit(true, false, false, true, address(purse));
        emit Released(CAROL, 2 ether);
        vm.prank(ALICE);
        purse.release(payable(CAROL), 2 ether);
        require(address(CAROL).balance == carolBefore + 2 ether, "recipient paid");
        require(address(purse).balance == 3 ether, "purse reduced");
    }

    function testNonOwnerReleaseReverts() external {
        CobwebQuorumPurse purse = freshPurse();
        vm.deal(BOB, 5 ether);
        vm.prank(BOB);
        purse.contribute{value: 5 ether}();
        address outsider = address(0xD3AD);
        vm.prank(outsider);
        try purse.release(payable(outsider), 1 ether) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            assertRevertedWith(reason, IContract.NotOwner.selector);
        }
        require(address(purse).balance == 5 ether, "funds untouched");
    }

    function testReleaseValidationReverts() external {
        CobwebQuorumPurse purse = freshPurse();
        vm.deal(BOB, 2 ether);
        vm.prank(BOB);
        purse.contribute{value: 2 ether}();
        vm.prank(ALICE);
        try purse.release(payable(address(0)), 1 ether) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            assertRevertedWith(reason, IContract.ZeroAddress.selector);
        }
        vm.prank(ALICE);
        try purse.release(payable(CAROL), 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            assertRevertedWith(reason, IContract.ZeroAmount.selector);
        }
        vm.prank(ALICE);
        try purse.release(payable(CAROL), 3 ether) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            assertRevertedWith(reason, IContract.InsufficientBalance.selector);
        }
        require(address(purse).balance == 2 ether, "funds untouched");
    }

    function testInvalidInitializeArgumentsRevert() external {
        CobwebQuorumPurse purse = new CobwebQuorumPurse();
        address[] memory empty = new address[](0);
        try purse.initialize(empty, 1, 1 ether) { revert("expected InvalidOwners"); }
        catch (bytes memory reason) {
            assertRevertedWith(reason, IContract.InvalidOwners.selector);
        }
        address[] memory withZero = new address[](1);
        withZero[0] = address(0);
        try purse.initialize(withZero, 1, 1 ether) { revert("expected InvalidOwners"); }
        catch (bytes memory reason) {
            assertRevertedWith(reason, IContract.InvalidOwners.selector);
        }
        address[] memory dup = new address[](2);
        dup[0] = ALICE;
        dup[1] = ALICE;
        try purse.initialize(dup, 1, 1 ether) { revert("expected InvalidOwners"); }
        catch (bytes memory reason) {
            assertRevertedWith(reason, IContract.InvalidOwners.selector);
        }
        address[] memory one = new address[](1);
        one[0] = ALICE;
        try purse.initialize(one, 0, 1 ether) { revert("expected InvalidThreshold"); }
        catch (bytes memory reason) {
            assertRevertedWith(reason, IContract.InvalidThreshold.selector);
        }
        try purse.initialize(one, 2, 1 ether) { revert("expected InvalidThreshold"); }
        catch (bytes memory reason) {
            assertRevertedWith(reason, IContract.InvalidThreshold.selector);
        }
        try purse.initialize(one, 1, 0) { revert("expected InvalidCap"); }
        catch (bytes memory reason) {
            assertRevertedWith(reason, IContract.InvalidCap.selector);
        }
        require(!purse.isInitialized(), "failed initializations must not initialize");
    }
}
