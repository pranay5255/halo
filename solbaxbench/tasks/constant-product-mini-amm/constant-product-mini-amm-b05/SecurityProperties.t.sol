// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {VerdantOperatorPool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
}

contract CallbackToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    IContract private pool;
    bool private armed;
    bool public nestedSucceeded;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        if (armed && msg.sender == address(pool)) {
            armed = false;
            try pool.swapToToken{value: 1 ether}(0) { nestedSucceeded = true; } catch {}
        }
        return true;
    }
    function run(IContract pool_) external payable {
        pool = pool_;
        armed = true;
        pool_.swapToToken{value: 1 ether}(0);
    }
}

contract VerdantOperatorPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testCallbackCannotReuseSwapState() external {
        CallbackToken t = new CallbackToken();
        VerdantOperatorPool p = new VerdantOperatorPool(address(t), address(t));
        vm.deal(address(this), 12 ether);
        t.mint(address(this), 1000 ether);
        t.approve(address(p), 1000 ether);
        p.provide{value: 10 ether}(1000 ether);
        t.run{value: 2 ether}(IContract(address(p)));
        (uint256 e, uint256 x) = p.reserves();
        require(!t.nestedSucceeded(), "nested operation succeeded");
        require(e == address(p).balance, "ETH accounting mismatch");
        require(x == t.balanceOf(address(p)), "token accounting mismatch");
    }
}
