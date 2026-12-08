// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LumenCapStakePool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "balance");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract LumenCapStakePoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testUnprivilegedCallerCannotRaiseOwnCap() external {
        MockToken token = new MockToken();
        LumenCapStakePool pool = new LumenCapStakePool(address(token), 100e18, 1e18);
        address rogue = address(0xB0B);
        token.mint(rogue, 1000e18);

        vm.prank(rogue);
        try pool.setAccountCap(rogue, 1000e18) {
            // unauthorized call accepted by flawed candidate
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong error");
        }

        require(pool.accountCap(rogue) == 100e18, "unprivileged caller changed cap");

        vm.prank(rogue);
        try pool.stake(500e18) {
            revert("stake above default cap accepted");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector)), "wrong error");
        }

        require(pool.staked(rogue) == 0, "rogue stake recorded");
    }
}
