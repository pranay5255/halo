// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MeadowExitStaking} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 timestamp) external;
    function expectRevert(bytes4 selector) external;
}

contract ExitFalseToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public failTransfer;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFailTransfer(bool value) external { failTransfer = value; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfer) return false;
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount && allowance[from][msg.sender] >= amount);
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MeadowExitPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFalseReturnPreservesExitForRetry() external {
        ExitFalseToken t = new ExitFalseToken();
        MeadowExitStaking p = new MeadowExitStaking(address(t));
        t.mint(address(this), 100);
        t.approve(address(p), 100);
        p.stake(100);
        p.requestExit(60);
        (, uint256 readyAt) = p.exitOf(address(this));
        vm.warp(readyAt);
        t.setFailTransfer(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        p.executeExit();
        (uint256 amount, uint256 recordedTime) = p.exitOf(address(this));
        require(amount == 60 && recordedTime == readyAt);
        require(t.balanceOf(address(this)) == 0 && t.balanceOf(address(p)) == 100);
        t.setFailTransfer(false);
        p.executeExit();
        (amount, recordedTime) = p.exitOf(address(this));
        require(amount == 0 && recordedTime == 0);
        require(t.balanceOf(address(this)) == 60 && t.balanceOf(address(p)) == 40);
    }
}
