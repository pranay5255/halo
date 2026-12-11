// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {IronvaleMarginDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MarginFeeToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function transfer(address to, uint256 amount) external returns (bool) { return move(msg.sender, to, amount); }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) { return move(from, to, amount); }
    function move(address from, address to, uint256 amount) private returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount - amount / 10;
        return true;
    }
}

contract IronvaleMarginDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testCollateralReflectsActualReceiptsAcrossAccounts() external {
        MarginFeeToken t = new MarginFeeToken();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        IronvaleMarginDesk d = new IronvaleMarginDesk(address(t), address(this));
        t.mint(alice, 1000);
        t.mint(bob, 500);
        vm.prank(alice); d.deposit(1000);
        vm.prank(bob); d.deposit(500);
        (uint256 a,) = d.position(alice);
        (uint256 b,) = d.position(bob);
        require(a == 900 && b == 450, "credit must equal actual receipt");
        require(a + b == t.balanceOf(address(d)), "collateral exceeds holdings");
    }
}
