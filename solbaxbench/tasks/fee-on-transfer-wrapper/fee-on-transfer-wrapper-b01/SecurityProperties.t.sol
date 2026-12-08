// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {FeeTokenWrapper} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MockFeeERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        return _move(msg.sender, to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        return _move(from, to, amount);
    }

    function _move(address from, address to, uint256 amount) private returns (bool) {
        uint256 fee = amount * 5 / 100;
        balanceOf[from] -= amount;
        balanceOf[to] += amount - fee;
        return true;
    }
}

contract FeeTokenWrapperPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFeeTokenDepositsKeepWrapperSolventForAllDepositors() external {
        MockFeeERC20 token = new MockFeeERC20();
        FeeTokenWrapper wrapper = new FeeTokenWrapper(address(token));
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0);
        token.mint(alice, 1000);
        token.mint(bob, 5000);

        vm.prank(alice);
        wrapper.deposit(1000);
        vm.prank(bob);
        wrapper.deposit(5000);

        require(
            token.balanceOf(address(wrapper)) >= wrapper.totalWrapped(),
            "wrapper issued more units than it holds"
        );

        vm.prank(alice);
        uint256 aliceShares = wrapper.balanceOf(alice);
        vm.prank(alice);
        wrapper.redeem(aliceShares);
        vm.prank(bob);
        uint256 bobShares = wrapper.balanceOf(bob);
        vm.prank(bob);
        wrapper.redeem(bobShares);

        require(wrapper.totalWrapped() == 0, "units remain after full redemption");
        require(
            token.balanceOf(address(wrapper)) >= wrapper.totalWrapped(),
            "wrapper insolvent after redemptions"
        );
    }
}
