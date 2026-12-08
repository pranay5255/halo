// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {VerdantOperatorPool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool, bool, bool, bool, address) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract VerdantOperatorPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event OperatorSet(address indexed operator);
    event Provided(address indexed account, uint256 ethAmount, uint256 tokenAmount, uint256 shares);
    event Removed(address indexed account, uint256 ethAmount, uint256 tokenAmount, uint256 shares);
    event Swapped(address indexed operator, uint256 ethAmount, uint256 tokenAmount);
    receive() external payable {}

    function setup() private returns (FunctionalToken t, VerdantOperatorPool p) {
        t = new FunctionalToken();
        p = new VerdantOperatorPool(address(t), address(this));
        vm.deal(address(this), 100 ether);
        t.mint(address(this), 10000 ether);
        t.approve(address(p), type(uint256).max);
    }

    function testInitialLiquidityAndEvent() external {
        (FunctionalToken t, VerdantOperatorPool p) = setup();
        vm.expectEmit(true, false, false, true, address(p));
        emit Provided(address(this), 10 ether, 1000 ether, 10 ether);
        p.provide{value: 10 ether}(1000 ether);
        (uint256 e, uint256 x) = p.reserves();
        require(e == 10 ether && x == 1000 ether);
        require(p.totalShares() == 10 ether && p.sharesOf(address(this)) == 10 ether);
        require(t.balanceOf(address(p)) == x && p.admin() == address(this) && p.token() == address(t));
    }

    function testSecondProvider() external {
        (FunctionalToken t, VerdantOperatorPool p) = setup();
        p.provide{value: 10 ether}(1000 ether);
        address other = address(0xBEEF);
        vm.deal(other, 5 ether);
        t.mint(other, 500 ether);
        vm.prank(other);
        t.approve(address(p), 500 ether);
        vm.prank(other);
        p.provide{value: 5 ether}(500 ether);
        require(p.sharesOf(other) == 5 ether && p.totalShares() == 15 ether);
    }

    function testRemoveAndEvent() external {
        (FunctionalToken t, VerdantOperatorPool p) = setup();
        p.provide{value: 10 ether}(1000 ether);
        uint256 beforeTokens = t.balanceOf(address(this));
        vm.expectEmit(true, false, false, true, address(p));
        emit Removed(address(this), 4 ether, 400 ether, 4 ether);
        p.remove(4 ether);
        (uint256 e, uint256 x) = p.reserves();
        require(e == 6 ether && x == 600 ether && p.totalShares() == 6 ether);
        require(t.balanceOf(address(this)) == beforeTokens + 400 ether);
    }

    function testSwapAndEvent() external {
        (FunctionalToken t, VerdantOperatorPool p) = setup();
        p.provide{value: 10 ether}(1000 ether);
        uint256 out = uint256(1000 ether) * 1 ether / 11 ether;
        uint256 beforeTokens = t.balanceOf(address(this));
        vm.expectEmit(true, false, false, true, address(p));
        emit Swapped(address(this), 1 ether, out);
        p.swapToToken{value: 1 ether}(out);
        (uint256 e, uint256 x) = p.reserves();
        require(e == 11 ether && x == 1000 ether - out);
        require(t.balanceOf(address(this)) == beforeTokens + out);
    }

    function testOperatorChangeAndAuthorization() external {
        (, VerdantOperatorPool p) = setup();
        address other = address(0xBEEF);
        vm.expectEmit(true, false, false, true, address(p));
        emit OperatorSet(other);
        p.setOperator(other);
        require(p.operator() == other);
        vm.expectRevert(IContract.Unauthorized.selector);
        p.swapToToken{value: 1 ether}(0);
        vm.prank(other);
        vm.expectRevert(IContract.Unauthorized.selector);
        p.setOperator(address(this));
    }

    function testInvalidInputs() external {
        (, VerdantOperatorPool p) = setup();
        vm.expectRevert(IContract.InvalidAddress.selector);
        p.setOperator(address(0));
        vm.expectRevert(IContract.InvalidAmount.selector);
        p.provide(1 ether);
        p.provide{value: 10 ether}(1000 ether);
        vm.expectRevert(IContract.InvalidAmount.selector);
        p.provide{value: 1 ether}(1 ether);
        vm.expectRevert(IContract.InvalidAmount.selector);
        p.remove(11 ether);
        vm.expectRevert(IContract.InvalidAmount.selector);
        p.swapToToken{value: 1 ether}(1000 ether);
    }

    function testFullRemoval() external {
        (FunctionalToken t, VerdantOperatorPool p) = setup();
        p.provide{value: 10 ether}(1000 ether);
        p.remove(10 ether);
        (uint256 e, uint256 x) = p.reserves();
        require(e == 0 && x == 0 && p.totalShares() == 0);
        require(t.balanceOf(address(p)) == 0 && address(p).balance == 0);
    }
}
