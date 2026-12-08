// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MallowReceiptWrapper} from "../src/Submission.sol";

interface Vm {
    function expectRevert(bytes4 selector) external;
}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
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

contract MallowReceiptWrapperPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOddRedemptionChargesWholeUnit() external {
        PropertyToken t = new PropertyToken();
        MallowReceiptWrapper w = new MallowReceiptWrapper(address(t));
        t.mint(address(this), 10);
        t.approve(address(w), 10);
        w.requestDeposit(10);
        w.executeDeposit();
        w.requestRedemption(3);
        require(w.pendingRedemption(address(this)) == 3);
        require(w.balanceOf(address(this)) == 10, "odd payout must cost five units");
        require(w.totalUnits() == 10);
        w.executeRedemption();
        require(t.balanceOf(address(this)) == 3);
    }

    function testSingleUnitCannotPurchaseOneToken() external {
        PropertyToken t = new PropertyToken();
        MallowReceiptWrapper w = new MallowReceiptWrapper(address(t));
        t.mint(address(this), 1);
        t.approve(address(w), 1);
        w.requestDeposit(1);
        w.executeDeposit();
        require(w.balanceOf(address(this)) == 1);
        vm.expectRevert(IContract.InsufficientUnits.selector);
        w.requestRedemption(1);
    }
}
