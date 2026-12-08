// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowbrookExitFund} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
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

contract WillowbrookPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testExecutionBurnsCeilingAtExecutionTime() external {
        PropertyToken t = new PropertyToken();
        WillowbrookExitFund f = new WillowbrookExitFund(address(t));
        address other = address(0xBEEF);
        t.mint(address(this), 10);
        t.approve(address(f), 10);
        f.contribute(10);
        t.mint(other, 10);
        vm.prank(other);
        t.approve(address(f), 10);
        vm.prank(other);
        f.contribute(10);
        f.requestAssets(4);
        t.mint(address(f), 10);
        uint256 oldSupply = f.totalShares();
        uint256 oldBalance = t.balanceOf(address(f));
        uint256 oldShares = f.sharesOf(address(this));
        f.executeRequest();
        uint256 burned = oldShares - f.sharesOf(address(this));
        require(burned * oldBalance >= 4 * oldSupply, "burn must cover assets");
        require(burned == 3, "expected ceiling");
        require(f.sharesOf(other) == 10);
        require(f.pendingAssets(address(this)) == 0);
    }

    function testSmallRequestCannotPayZeroShares() external {
        PropertyToken t = new PropertyToken();
        WillowbrookExitFund f = new WillowbrookExitFund(address(t));
        t.mint(address(this), 10);
        t.approve(address(f), 10);
        f.contribute(10);
        f.requestAssets(1);
        t.mint(address(f), 10);
        f.executeRequest();
        require(f.sharesOf(address(this)) == 9, "positive withdrawal must burn shares");
        require(f.totalShares() == 9 && t.balanceOf(address(f)) == 19);
    }
}
