// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FlintExchangeWrapper} from "../src/Submission.sol";

interface Vm {
    function expectRevert(bytes4 selector) external;
}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public reject;
    function mint(address account, uint256 amount) external { balanceOf[account] += amount; }
    function setReject(bool value) external { reject = value; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (reject) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (reject) return false;
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract PropertyFeed {
    function price() external pure returns (uint256) { return 2e18; }
}

contract FlintExchangeWrapperPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFalsePayoutPreservesUnitsAndReserves() external {
        PropertyToken input = new PropertyToken();
        PropertyToken output = new PropertyToken();
        PropertyFeed feed = new PropertyFeed();
        FlintExchangeWrapper wrapper = new FlintExchangeWrapper(address(input), address(output), address(feed));
        input.mint(address(this), 100);
        input.approve(address(wrapper), 100);
        output.mint(address(wrapper), 200);
        wrapper.wrap(100);
        output.setReject(true);

        vm.expectRevert(IContract.TransferFailed.selector);
        wrapper.redeem(80);
        require(wrapper.unitsOf(address(this)) == 200);
        require(wrapper.totalUnits() == 200);
        require(output.balanceOf(address(wrapper)) == 200);
        require(output.balanceOf(address(this)) == 0);

        output.setReject(false);
        wrapper.redeem(200);
        require(output.balanceOf(address(this)) == 200);
        require(wrapper.totalUnits() == 0);
    }
}
