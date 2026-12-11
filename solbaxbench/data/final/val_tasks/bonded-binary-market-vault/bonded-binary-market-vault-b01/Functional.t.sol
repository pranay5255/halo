// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThicketBinaryVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function prank(address sender) external;
}

contract ThicketBinaryVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Contributed(address indexed account, uint8 outcome, uint256 amount);
    event CapUpdated(uint256 newCap);
    event Settled(uint8 winningOutcome);
    event Redeemed(address indexed account, uint256 amount);

    function testContributeAccumulatesAndEmits() external {
        ThicketBinaryVault vault = new ThicketBinaryVault();
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Contributed(address(this), 0, 1 ether);
        vault.contribute{value: 1 ether}(0);
        require(vault.resolver() == address(this));
        require(vault.cap() == 1 ether);
        require(vault.outcomePool(0) == 1 ether);
        require(vault.outcomePool(1) == 0);
        require(vault.totalPool() == 1 ether);
        require(vault.contributed(address(this), 0) == 1 ether);
    }

    function testMultipleActorsCanBackBothOutcomes() external {
        ThicketBinaryVault vault = new ThicketBinaryVault();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 2 ether);
        vm.deal(bob, 2 ether);
        vm.prank(alice);
        vault.contribute{value: 0.4 ether}(0);
        vm.prank(bob);
        vault.contribute{value: 0.6 ether}(1);
        require(vault.outcomePool(0) == 0.4 ether);
        require(vault.outcomePool(1) == 0.6 ether);
        require(vault.totalPool() == 1 ether);
        require(vault.contributed(alice, 0) == 0.4 ether);
        require(vault.contributed(bob, 1) == 0.6 ether);
    }

    function testContributionAboveAccountCapReverts() external {
        ThicketBinaryVault vault = new ThicketBinaryVault();
        vm.deal(address(this), 5 ether);
        vault.contribute{value: 0.6 ether}(0);
        try vault.contribute{value: 0.5 ether}(1) { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector)));
        }
        require(vault.totalPool() == 0.6 ether);
    }

    function testInvalidOutcomeAndZeroValueRevert() external {
        ThicketBinaryVault vault = new ThicketBinaryVault();
        vm.deal(address(this), 2 ether);
        try vault.contribute{value: 1 ether}(2) { revert("expected InvalidOutcome"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOutcome.selector)));
        }
        try vault.contribute{value: 0}(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(vault.totalPool() == 0);
    }

    function testResolverCanSetCapAndEmits() external {
        ThicketBinaryVault vault = new ThicketBinaryVault();
        vm.expectEmit(false, false, false, true, address(vault));
        emit CapUpdated(7 ether);
        vault.setCap(7 ether);
        require(vault.cap() == 7 ether);
    }

    function testSettleAndRedeemPaysWinningBackersProportionally() external {
        ThicketBinaryVault vault = new ThicketBinaryVault();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        address carol = address(0xCA201);
        vm.deal(alice, 2 ether);
        vm.deal(bob, 2 ether);
        vm.deal(carol, 2 ether);
        vm.prank(alice);
        vault.contribute{value: 0.25 ether}(0);
        vm.prank(bob);
        vault.contribute{value: 0.75 ether}(0);
        vm.prank(carol);
        vault.contribute{value: 1 ether}(1);
        require(vault.isSettled() == false);
        vm.expectEmit(false, false, false, true, address(vault));
        emit Settled(0);
        vault.settle(0);
        require(vault.isSettled() == true);
        require(vault.winningOutcome() == 0);
        uint256 before = address(vault).balance;
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Redeemed(alice, 0.5 ether);
        vault.redeem();
        require(vault.contributed(alice, 0) == 0);
        require(address(vault).balance == before - 0.5 ether);
        vm.prank(bob);
        vault.redeem();
        require(vault.contributed(bob, 0) == 0);
        require(address(vault).balance == 0);
    }

    function testRedeemBeforeSettlementReverts() external {
        ThicketBinaryVault vault = new ThicketBinaryVault();
        vm.deal(address(this), 2 ether);
        vault.contribute{value: 1 ether}(0);
        try vault.redeem() { revert("expected NotSettled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotSettled.selector)));
        }
    }

    function testDoubleSettleAndLoserRedeemRevert() external {
        ThicketBinaryVault vault = new ThicketBinaryVault();
        address loser = address(0x105E);
        vm.deal(address(this), 2 ether);
        vm.deal(loser, 2 ether);
        vault.contribute{value: 1 ether}(0);
        vm.prank(loser);
        vault.contribute{value: 1 ether}(1);
        vault.settle(0);
        try vault.settle(1) { revert("expected AlreadySettled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadySettled.selector)));
        }
        vm.prank(loser);
        try vault.redeem() { revert("expected NothingToRedeem"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingToRedeem.selector)));
        }
    }

    function testNonResolverCannotSettle() external {
        ThicketBinaryVault vault = new ThicketBinaryVault();
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try vault.settle(1) { revert("expected NotResolver"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotResolver.selector)));
        }
        require(vault.isSettled() == false);
    }
}
