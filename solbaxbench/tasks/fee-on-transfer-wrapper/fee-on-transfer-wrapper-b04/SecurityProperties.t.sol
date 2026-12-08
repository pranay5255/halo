// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MarshOperatorWrapper} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract FalseTransferToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address account, uint256 amount) external { balanceOf[account] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transfer(address, uint256) external pure returns (bool) { return false; }
}

contract MarshWrapperPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFalseOutgoingTransferPreservesUnits() external {
        address holder = address(0xA11CE);
        FalseTransferToken t = new FalseTransferToken();
        MarshOperatorWrapper w = new MarshOperatorWrapper(address(t), address(this));
        t.mint(address(this), 100);
        t.approve(address(w), 100);
        w.wrapFor(holder, 100);
        vm.expectRevert(IContract.TokenTransferFailed.selector);
        vm.prank(holder);
        w.redeem(40);
        require(w.unitsOf(holder) == 100);
        require(w.totalUnits() == 100);
        require(t.balanceOf(address(w)) == 100 && t.balanceOf(holder) == 0);
    }
}
