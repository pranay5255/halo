// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HollowbrookStreamVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
}

contract HelperToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract RogueToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address, uint256) external pure returns (bool) {
        return false;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract HollowbrookStreamVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant EMPLOYER = address(0xE1);
    address private constant EMPLOYEE = address(0xE2);

    function testPayoutRecordRequiresTokensMoved() external {
        RogueToken rogue = new RogueToken();
        HollowbrookStreamVault vault =
            new HollowbrookStreamVault(address(rogue), EMPLOYER, EMPLOYEE, 1000, 0, 50);
        rogue.mint(EMPLOYER, 1000 ether);
        vm.prank(EMPLOYER);
        vault.fund(1000 ether);
        vm.warp(501);
        vm.prank(EMPLOYEE);
        try vault.withdraw() {
            require(
                rogue.balanceOf(EMPLOYEE) == vault.withdrawnByEmployee(),
                "payout record advanced while employee received nothing"
            );
        } catch {}
        require(
            vault.withdrawnByEmployee() == rogue.balanceOf(EMPLOYEE),
            "recorded payout must equal tokens actually delivered"
        );
    }

    function testCancelSplitSumsToDepositExactly() external {
        HelperToken token = new HelperToken();
        HollowbrookStreamVault vault =
            new HollowbrookStreamVault(address(token), EMPLOYER, EMPLOYEE, 1000, 0, 50);
        token.mint(EMPLOYER, 999);
        vm.prank(EMPLOYER);
        vault.fund(999);
        vm.prank(EMPLOYEE);
        try vault.requestCancel() { revert("cancel request must be employer-only"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotEmployer.selector)));
        }
        vm.warp(501);
        vm.prank(EMPLOYER);
        vault.requestCancel();
        vm.warp(551);
        vm.prank(EMPLOYER);
        vault.executeCancel();
        require(
            token.balanceOf(EMPLOYEE) + token.balanceOf(EMPLOYER) == 999,
            "employee plus employer payouts must equal the deposit exactly"
        );
        require(token.balanceOf(address(vault)) == 0, "no tokens may remain stranded");
        vm.prank(EMPLOYER);
        try vault.executeCancel() { revert("cancellation must execute only once"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyCancelled.selector)));
        }
    }
}
