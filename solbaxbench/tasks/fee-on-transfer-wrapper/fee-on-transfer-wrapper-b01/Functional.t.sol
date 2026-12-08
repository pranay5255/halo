// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FeeTokenWrapper} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockERC20 {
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

contract FeeTokenWrapperFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Wrapped(address indexed account, uint256 requested, uint256 credited);
    event Unwrapped(address indexed account, uint256 burned, uint256 amount);

    function testDepositMintsAndPullsTokens() external {
        MockERC20 token = new MockERC20();
        FeeTokenWrapper wrapper = new FeeTokenWrapper(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(wrapper));
        emit Wrapped(alice, 100, 100);
        wrapper.deposit(100);
        require(wrapper.balanceOf(alice) == 100);
        require(wrapper.totalWrapped() == 100);
        require(token.balanceOf(address(wrapper)) == 100);
        require(token.balanceOf(alice) == 900);
    }

    function testRedeemBurnsAndReturnsTokens() external {
        MockERC20 token = new MockERC20();
        FeeTokenWrapper wrapper = new FeeTokenWrapper(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.prank(alice);
        wrapper.deposit(100);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(wrapper));
        emit Unwrapped(alice, 40, 40);
        wrapper.redeem(40);
        require(wrapper.balanceOf(alice) == 60);
        require(wrapper.totalWrapped() == 60);
        require(token.balanceOf(alice) == 940);
        require(token.balanceOf(address(wrapper)) == 60);
    }

    function testSecondDepositorAccumulatesIndependently() external {
        MockERC20 token = new MockERC20();
        FeeTokenWrapper wrapper = new FeeTokenWrapper(address(token));
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0);
        token.mint(alice, 100);
        token.mint(bob, 50);
        vm.prank(alice);
        wrapper.deposit(100);
        vm.prank(bob);
        wrapper.deposit(50);
        require(wrapper.balanceOf(alice) == 100 && wrapper.balanceOf(bob) == 50);
        require(wrapper.totalWrapped() == 150);
        require(token.balanceOf(address(wrapper)) == 150);
    }

    function testZeroDepositReverts() external {
        MockERC20 token = new MockERC20();
        FeeTokenWrapper wrapper = new FeeTokenWrapper(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        try wrapper.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(wrapper.totalWrapped() == 0);
    }

    function testZeroRedeemReverts() external {
        MockERC20 token = new MockERC20();
        FeeTokenWrapper wrapper = new FeeTokenWrapper(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        wrapper.deposit(100);
        vm.prank(alice);
        try wrapper.redeem(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testRedeemAboveBalanceReverts() external {
        MockERC20 token = new MockERC20();
        FeeTokenWrapper wrapper = new FeeTokenWrapper(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        wrapper.deposit(100);
        vm.prank(alice);
        try wrapper.redeem(101) { revert("expected InsufficientWrapped"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientWrapped.selector)));
        }
        require(wrapper.balanceOf(alice) == 100);
    }
}
